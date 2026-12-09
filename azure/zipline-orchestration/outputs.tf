output "ingress_load_balancer_hostname" {
  description = "Load balancer hostname for the public ingress controller."
  value       = module.zipline_orchestration.ingress_load_balancer_hostname
}

output "ingress_load_balancer_ip" {
  description = "Load balancer IP for the public ingress controller."
  value       = module.zipline_orchestration.ingress_load_balancer_ip
}

output "ingress_load_balancer_target" {
  description = "Provider-neutral DNS target for the public ingress controller."
  value       = module.zipline_orchestration.ingress_load_balancer_target
}

output "artifact_container_name" {
  description = "Azure storage container used for Zipline artifacts."
  value       = local.artifact_container_name
}

output "warehouse_container_name" {
  description = "Azure storage container used for the Zipline warehouse."
  value       = azurerm_storage_container.this[local.warehouse_container_name].name
}

output "logs_container_name" {
  description = "Azure storage container used for Zipline logs."
  value       = azurerm_storage_container.this[local.logs_container_name].name
}

output "resource_group_name" {
  description = "Azure resource group for the Crucible deployment."
  value       = azurerm_resource_group.main.name
}

output "aks_cluster_name" {
  description = "AKS cluster name."
  value       = azurerm_kubernetes_cluster.main.name
}

output "aks_oidc_issuer_url" {
  description = "AKS OIDC issuer URL used by workload identity federations."
  value       = azurerm_kubernetes_cluster.main.oidc_issuer_url
}

output "keyvault_name" {
  description = "Azure Key Vault used for orchestration secrets."
  value       = local.keyvault_name
}

output "keyvault_id" {
  description = "Resource ID of the Azure Key Vault used for orchestration secrets."
  value       = local.keyvault_id
}

output "postgres_fqdn" {
  description = "Azure PostgreSQL FQDN used by Zipline orchestration."
  value       = azurerm_postgresql_flexible_server.main.fqdn
}

output "workload_identity_client_id" {
  description = "Azure workload identity client ID used by orchestration pods."
  value       = local.workload_identity_client_id
}

output "monitor_workspace_id" {
  description = "Azure Monitor workspace used for managed Prometheus metrics."
  value       = azurerm_monitor_workspace.prometheus.id
}

output "prometheus_data_collection_rule_id" {
  description = "Azure Monitor data collection rule associated with AKS managed Prometheus."
  value       = azurerm_monitor_data_collection_rule.prometheus.id
}

output "prometheus_query_endpoint" {
  description = "PromQL query endpoint passed to the Zipline UI."
  value       = azurerm_monitor_workspace.prometheus.query_endpoint
}

output "fetcher_cosmos_endpoint" {
  description = "Endpoint for the Terraform-managed fetcher Cosmos DB account."
  value       = local.deploy_fetcher ? azurerm_cosmosdb_account.fetcher[0].endpoint : ""
}

output "event_hubs_namespace_name" {
  description = "Event Hubs namespace used as the streaming source, or empty when Event Hubs is off."
  value       = local.event_hubs_enabled ? azurerm_eventhub_namespace.main[0].name : ""
}

output "event_hubs_kafka_bootstrap" {
  description = "Kafka bootstrap server for the Event Hubs namespace, or empty when Event Hubs is off."
  value       = local.event_hubs_enabled ? local.event_hubs_kafka_bootstrap : ""
}

output "event_hubs_jaas_secret_uri" {
  description = "Key Vault URI of the SASL JAAS config that Flink jobs use to read Event Hubs."
  value       = local.event_hubs_enabled ? azurerm_key_vault_secret.event_hubs_jaas[0].versionless_id : ""
}

output "event_hubs_schema_group" {
  description = "Event Hubs schema registry group for Avro schemas."
  value       = local.event_hubs_enabled ? azurerm_eventhub_namespace_schema_group.main[0].name : ""
}
