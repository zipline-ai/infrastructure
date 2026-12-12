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
    condition     = length(azurerm_eventhub_namespace.main) == 0 && length(azurerm_key_vault_secret.event_hubs_jaas) == 0 && length(azurerm_role_assignment.event_hub_senders) == 0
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

run "spark_executor_pool_is_always_nvme" {
  command = plan
  variables {
    azure = {
      location             = "westus2"
      storage_account_name = "teststorage"
      tenant_id            = "00000000-0000-0000-0000-000000000001"
      node_pools = {
        other     = { vm_size = "Standard_D4s_v5" }
        sparkexec = { vm_size = "Standard_D8s_v5", os_disk_type = "Managed" }
      }
    }
  }
  assert {
    condition     = contains(keys(azurerm_kubernetes_cluster_node_pool.user), "other")
    error_message = "The executor pool must keep the other configured node_pools."
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].vm_size == "Standard_D8ds_v7" &&
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].enable_auto_scaling &&
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].min_count == 0 &&
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].max_count == 1
    )
    error_message = "The executor pool must autoscale from zero to one Standard_D8ds_v7 node, replacing a sparkexec entry in node_pools."
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].os_disk_type == "Ephemeral" &&
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].os_disk_size_gb == 440
    )
    error_message = "The executor pool must put the ephemeral OS disk (and so kubelet emptyDirs) on the whole 440 GiB NVMe disk."
  }
  assert {
    condition = azurerm_kubernetes_cluster_node_pool.user["sparkexec"].node_labels == tomap({
      "zipline.ai/engine" = "spark"
      "zipline.ai/role"   = "executor"
    })
    error_message = "The executor pool must carry the Crucible Spark executor labels."
  }
  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.user["sparkexec"].node_taints == tolist(["zipline.ai/workload=spark:NoSchedule"])
    error_message = "The executor pool must carry only the Spark taint."
  }
}

run "spark_executor_pool_overrides" {
  command = plan
  variables {
    azure = {
      location             = "westus2"
      storage_account_name = "teststorage"
      tenant_id            = "00000000-0000-0000-0000-000000000001"
      spark_executor_pool = {
        vm_size         = "Standard_D16ds_v7"
        os_disk_size_gb = 880
        max_count       = 2
      }
    }
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].vm_size == "Standard_D16ds_v7" &&
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].os_disk_size_gb == 880 &&
      azurerm_kubernetes_cluster_node_pool.user["sparkexec"].max_count == 2
    )
    error_message = "spark_executor_pool overrides must reach the node pool."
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
        hubs = {
          "user-activities" = { partition_count = 4, sender_principal_ids = ["00000000-0000-0000-0000-0000000000c1"] }
          "purchases"       = {}
        }
      }
    }
  }
  # Known ids let the scope assert tell a hub scope from the namespace. Every hub gets this id.
  override_resource {
    target          = azurerm_eventhub.main
    override_during = plan
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.EventHub/namespaces/test-zipline-events/eventhubs/user-activities"
    }
  }
  override_resource {
    target          = azurerm_eventhub_namespace.main
    override_during = plan
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.EventHub/namespaces/test-zipline-events"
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
    condition     = toset(keys(azurerm_role_assignment.event_hub_senders)) == toset(["user-activities/00000000-0000-0000-0000-0000000000c1"])
    error_message = "Only hubs that list sender_principal_ids may grant send access, one grant per listed principal."
  }
  assert {
    condition = (
      azurerm_role_assignment.event_hub_senders["user-activities/00000000-0000-0000-0000-0000000000c1"].role_definition_name == "Azure Event Hubs Data Sender" &&
      azurerm_role_assignment.event_hub_senders["user-activities/00000000-0000-0000-0000-0000000000c1"].principal_id == "00000000-0000-0000-0000-0000000000c1" &&
      azurerm_role_assignment.event_hub_senders["user-activities/00000000-0000-0000-0000-0000000000c1"].scope == azurerm_eventhub.main["user-activities"].id
    )
    error_message = "A listed sender must get Data Sender scoped to its hub, not to the namespace."
  }
  assert {
    condition     = output.event_hubs_kafka_bootstrap == "test-zipline-events.servicebus.windows.net:9093"
    error_message = "The Kafka bootstrap output must point at the namespace's port 9093."
  }
}
