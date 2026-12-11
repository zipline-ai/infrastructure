mock_provider "azurerm" {
  mock_data "azurerm_storage_account" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/teststorage" }
  }
}
mock_provider "azuread" {}
mock_provider "cloudflare" {}
mock_provider "helm" {}
mock_provider "kubernetes" {}
mock_provider "random" {}
mock_provider "tls" {}

# Only the root's own locals and resources are asserted here.
override_module {
  target = module.zipline_orchestration
}

variables {
  orchestration = {
    deployment = { customer_name = "test", artifact_prefix = "abfss://zipline-test-artifacts@teststorage.dfs.core.windows.net/zipline/artifacts", zipline_version = "nightly" }
  }
  azure = {
    location             = "westus2"
    storage_account_name = "teststorage"
    tenant_id            = "00000000-0000-0000-0000-000000000001"
  }
}

run "storage_defaults_follow_other_clouds" {
  command = plan
  assert {
    condition     = local.warehouse_container_name == "zipline-test-warehouse"
    error_message = "Without warehouse_container_name the warehouse must be named zipline-<customer>-warehouse, like the AWS and GCP buckets."
  }
  assert {
    condition     = local.storage_container_names == toset(["zipline-test-artifacts", "zipline-test-warehouse", "zipline-logs-test"])
    error_message = "By default the root creates the artifact, warehouse, and logs containers."
  }
  assert {
    condition     = length(azurerm_eventhub_namespace.main) == 0 && length(azurerm_key_vault_secret.event_hubs_jaas) == 0
    error_message = "Event Hubs must stay off unless enabled."
  }
}

run "explicit_warehouse_name_wins" {
  command = plan
  variables {
    azure = {
      location                 = "westus2"
      storage_account_name     = "teststorage"
      tenant_id                = "00000000-0000-0000-0000-000000000001"
      warehouse_container_name = "warehouse"
    }
  }
  assert {
    condition     = local.warehouse_container_name == "warehouse"
    error_message = "An explicit warehouse_container_name must be kept, so existing installs keep their container."
  }
}

run "unmanaged_artifact_container_is_not_created" {
  command = plan
  variables {
    azure = {
      location                   = "westus2"
      storage_account_name       = "teststorage"
      tenant_id                  = "00000000-0000-0000-0000-000000000001"
      artifact_container_managed = false
    }
  }
  assert {
    condition     = !contains(keys(azurerm_storage_container.this), "zipline-test-artifacts")
    error_message = "A pre-created artifact container (one that also holds Terraform state) must not be managed here."
  }
  assert {
    condition     = output.artifact_container_name == "zipline-test-artifacts"
    error_message = "The artifact container output must still report the container name."
  }
}

run "fixed_size_node_pools_drop_min_max" {
  command = plan
  variables {
    azure = {
      location             = "westus2"
      storage_account_name = "teststorage"
      tenant_id            = "00000000-0000-0000-0000-000000000001"
      default_node_pool    = { vm_size = "Standard_E4s_v5", node_count = 3, auto_scaling_enabled = false }
      node_pools = {
        fixed = { vm_size = "Standard_E4s_v5", node_count = 1, auto_scaling_enabled = false }
      }
    }
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster.main.default_node_pool[0].node_count == 3 &&
      azurerm_kubernetes_cluster.main.default_node_pool[0].min_count == null &&
      azurerm_kubernetes_cluster.main.default_node_pool[0].max_count == null
    )
    error_message = "A fixed-size default pool must set node_count and leave min_count/max_count unset."
  }
  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.user["fixed"].min_count == null && azurerm_kubernetes_cluster_node_pool.user["fixed"].max_count == null
    error_message = "A fixed-size user pool must leave min_count/max_count unset."
  }
}

run "spark_nvme_executor_pool_is_off_by_default" {
  command = plan
  assert {
    condition     = !contains(keys(azurerm_kubernetes_cluster_node_pool.user), "sparknvme")
    error_message = "The NVMe Spark executor pool must not exist unless spark_nvme_executor_pool.enabled is set."
  }
}

run "spark_nvme_executor_pool_when_enabled" {
  command = plan
  variables {
    azure = {
      location                 = "westus2"
      storage_account_name     = "teststorage"
      tenant_id                = "00000000-0000-0000-0000-000000000001"
      node_pools               = { other = { vm_size = "Standard_D4s_v5" } }
      spark_nvme_executor_pool = { enabled = true }
    }
  }
  assert {
    condition     = contains(keys(azurerm_kubernetes_cluster_node_pool.user), "other")
    error_message = "Enabling the NVMe pool must keep the configured node_pools."
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].vm_size == "Standard_D4ds_v7" &&
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].enable_auto_scaling &&
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].min_count == 0 &&
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].max_count == 1
    )
    error_message = "The NVMe pool must autoscale from zero to one Standard_D4ds_v7 node by default."
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].os_disk_type == "Ephemeral" &&
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].os_disk_size_gb == 220
    )
    error_message = "The NVMe pool must put the ephemeral OS disk (and so kubelet emptyDirs) on the whole 220 GiB NVMe disk."
  }
  assert {
    condition = azurerm_kubernetes_cluster_node_pool.user["sparknvme"].node_labels == tomap({
      "zipline.ai/engine"     = "spark"
      "zipline.ai/role"       = "executor"
      "zipline.ai/local-disk" = "nvme"
    })
    error_message = "The NVMe pool must carry the Crucible Spark executor labels plus zipline.ai/local-disk=nvme."
  }
  assert {
    condition = (
      contains(azurerm_kubernetes_cluster_node_pool.user["sparknvme"].node_taints, "zipline.ai/workload=spark:NoSchedule") &&
      contains(azurerm_kubernetes_cluster_node_pool.user["sparknvme"].node_taints, "zipline.ai/local-disk=nvme:NoSchedule")
    )
    error_message = "The NVMe pool must be tainted so ordinary Spark executors do not land on it."
  }
}

run "spark_nvme_executor_pool_overrides" {
  command = plan
  variables {
    azure = {
      location             = "westus2"
      storage_account_name = "teststorage"
      tenant_id            = "00000000-0000-0000-0000-000000000001"
      spark_nvme_executor_pool = {
        enabled         = true
        vm_size         = "Standard_D8ds_v7"
        os_disk_size_gb = 440
        max_count       = 2
        node_taints     = ["zipline.ai/workload=spark:NoSchedule"]
      }
    }
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].vm_size == "Standard_D8ds_v7" &&
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].os_disk_size_gb == 440 &&
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].max_count == 2 &&
      azurerm_kubernetes_cluster_node_pool.user["sparknvme"].node_taints == tolist(["zipline.ai/workload=spark:NoSchedule"])
    )
    error_message = "spark_nvme_executor_pool overrides must reach the node pool."
  }
}

run "event_hubs_streaming_source" {
  command = plan
  variables {
    azure = {
      location             = "westus2"
      storage_account_name = "teststorage"
      tenant_id            = "00000000-0000-0000-0000-000000000001"
      event_hubs = {
        enabled = true
        hubs    = { "user-activities" = { partition_count = 4 }, "purchases" = {} }
      }
    }
  }
  assert {
    condition     = azurerm_eventhub_namespace.main[0].name == "test-zipline-events" && azurerm_eventhub_namespace.main[0].sku == "Standard"
    error_message = "The namespace must default to <customer>-zipline-events on the Standard tier, which serves the Kafka endpoint."
  }
  assert {
    condition = (
      azurerm_eventhub.main["user-activities"].partition_count == 4 &&
      azurerm_eventhub.main["purchases"].partition_count == 2 &&
      length(azurerm_eventhub_consumer_group.main) == 2
    )
    error_message = "Each listed hub needs its own event hub and consumer group, with a 2-partition default."
  }
  assert {
    condition     = azurerm_key_vault_secret.event_hubs_jaas[0].name == "eventhubs-sasl-jaas-config"
    error_message = "The Kafka SASL JAAS config must be stored in the orchestration Key Vault."
  }
  assert {
    condition     = toset(keys(azurerm_role_assignment.workload_event_hubs)) == toset(["Azure Event Hubs Data Receiver", "Azure Event Hubs Data Sender", "Schema Registry Reader"])
    error_message = "The workload identity must be able to read, write, and look up schemas."
  }
  assert {
    condition     = output.event_hubs_kafka_bootstrap == "test-zipline-events.servicebus.windows.net:9093"
    error_message = "The Kafka bootstrap output must point at the namespace's port 9093."
  }
}
