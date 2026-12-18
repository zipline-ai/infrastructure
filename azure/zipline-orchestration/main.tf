variable "orchestration" {
  description = "Shared Zipline orchestration install inputs consumed by modules/zipline-orchestration."
  type        = any

  validation {
    condition     = can(regex("^(abfss|wasbs)://[^@/]+@[^/]+/.+", trimspace(try(var.orchestration.deployment.artifact_prefix, ""))))
    error_message = "orchestration.deployment.artifact_prefix must be an ABFS/WASBS URI such as abfss://artifacts@example.dfs.core.windows.net/zipline/artifacts."
  }
}

variable "azure" {
  description = "Azure-specific orchestration wrapper inputs."
  type        = any

  validation {
    condition = alltrue([
      for key in [
        "location",
        "storage_account_name",
      ] : trimspace(tostring(try(var.azure[key], ""))) != ""
    ])
    error_message = "azure must include non-empty location and storage_account_name."
  }

  validation {
    condition = (
      trimspace(tostring(try(var.azure.existing_keyvault_id, ""))) == "" ||
      can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.KeyVault/vaults/[^/]+/?$", trimspace(tostring(try(var.azure.existing_keyvault_id, "")))))
    )
    error_message = "azure.existing_keyvault_id must be an Azure Key Vault resource ID when set."
  }
}

# Generated here, not in modules/zipline-orchestration, so that installs bringing their own
# polaris-token-broker Secret need no tls provider.
module "polaris_token_broker_key" {
  source = "../../modules/zipline-polaris-token-broker-key"
}

moved {
  from = module.zipline_orchestration.tls_private_key.polaris_token_broker
  to   = module.polaris_token_broker_key.tls_private_key.this
}

module "zipline_orchestration" {
  source = "../../modules/zipline-orchestration"

  orchestration        = var.orchestration
  provider_context     = local.provider_context
  polaris_token_broker = module.polaris_token_broker_key.polaris_token_broker

  depends_on = [
    azurerm_kubernetes_cluster_node_pool.user,
    azurerm_key_vault_secret.db_password,
    azurerm_key_vault_secret.db_username,
    azurerm_private_endpoint.postgres,
    azurerm_private_endpoint.cosmos,
    azurerm_cosmosdb_sql_database.fetcher,
    azurerm_storage_data_lake_gen2_path.spark_events,
    azurerm_monitor_data_collection_rule_association.prometheus_endpoint,
    azurerm_monitor_data_collection_rule_association.prometheus_rule,
    azurerm_role_assignment.aks_monitoring_metrics_publisher,
    azurerm_role_assignment.workload_monitoring_reader,
    kubernetes_config_map_v1.ama_metrics_settings,
    kubernetes_config_map_v1.ama_metrics_prometheus_config,
    azurerm_role_assignment.workload_keyvault_secrets_user,
    azurerm_role_assignment.workload_storage,
    azurerm_role_assignment.starrocks_kubelet_storage,
    azurerm_role_assignment.aks_acr_pull,
    azurerm_eventhub_consumer_group.main,
    azurerm_key_vault_secret.event_hubs_jaas,
    azurerm_role_assignment.workload_event_hubs,
  ]
}
