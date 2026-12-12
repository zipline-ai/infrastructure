# Event Hubs is the Azure streaming source. Flink jobs read it through its Kafka endpoint
# (port 9093, SASL PLAIN), so the namespace must be Standard tier or higher. Jobs get the
# SASL JAAS config from Key Vault, the same way the canary team configs reference it.
locals {
  event_hubs = merge({
    enabled                   = false
    namespace_name            = ""
    sku                       = "Standard"
    capacity                  = 1
    hubs                      = { "user-activities" = {} }
    consumer_group            = "zipline"
    authorization_rule_name   = "zipline-listen-send"
    jaas_secret_name          = "eventhubs-sasl-jaas-config"
    schema_group_name         = "zipline"
    schema_compatibility      = "None"
    workload_role_definitions = ["Azure Event Hubs Data Receiver", "Azure Event Hubs Data Sender", "Schema Registry Reader"]
    capture                   = {}
  }, try(local.cloud_args.event_hubs, {}))

  # Capture writes Avro files to the shared storage account so Spark can rebuild event
  # tables from what was published. Paths land under
  # <container>/<path_prefix>/<namespace>/<hub>/<partition>-<timestamp>.avro.
  event_hubs_capture = merge({
    enabled             = false
    container_name      = local.artifact_container_name
    path_prefix         = "${local.deployment.customer_name}/capture"
    interval_in_seconds = 900
    size_limit_in_bytes = 314572800
  }, local.event_hubs.capture)

  event_hubs_enabled        = local.event_hubs.enabled
  event_hubs_namespace_name = local.event_hubs.namespace_name != "" ? local.event_hubs.namespace_name : "${local.name_prefix}-zipline-events"
  event_hub_topics = {
    for name, hub in local.event_hubs.hubs : name => {
      partition_count   = try(hub.partition_count, 2)
      message_retention = try(hub.message_retention, 1)
    }
  }
  # One grant per hub and listed principal, keyed "<hub>/<object id>".
  event_hub_senders = {
    for grant in flatten([
      for name, hub in local.event_hubs.hubs : [
        for principal_id in try(hub.sender_principal_ids, []) : { hub = name, principal_id = principal_id }
      ]
    ]) : "${grant.hub}/${grant.principal_id}" => grant
  }
  event_hubs_kafka_bootstrap = "${local.event_hubs_namespace_name}.servicebus.windows.net:9093"
}

resource "azurerm_eventhub_namespace" "main" {
  count = local.event_hubs_enabled ? 1 : 0

  name                = local.event_hubs_namespace_name
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = local.event_hubs.sku
  capacity            = local.event_hubs.capacity
  minimum_tls_version = "1.2"

  # SASL PLAIN over the Kafka endpoint authenticates with a connection string.
  local_authentication_enabled = true
}

resource "azurerm_eventhub" "main" {
  for_each = local.event_hubs_enabled ? local.event_hub_topics : {}

  name                = each.key
  namespace_name      = azurerm_eventhub_namespace.main[0].name
  resource_group_name = azurerm_resource_group.main.name
  partition_count     = each.value.partition_count
  message_retention   = each.value.message_retention

  dynamic "capture_description" {
    for_each = local.event_hubs_capture.enabled ? [1] : []
    content {
      enabled             = true
      encoding            = "Avro"
      interval_in_seconds = local.event_hubs_capture.interval_in_seconds
      size_limit_in_bytes = local.event_hubs_capture.size_limit_in_bytes
      skip_empty_archives = true

      destination {
        name                = "EventHubArchive.AzureBlockBlob"
        archive_name_format = "${local.event_hubs_capture.path_prefix}/{Namespace}/{EventHub}/{PartitionId}-{Year}-{Month}-{Day}T{Hour}-{Minute}-{Second}"
        blob_container_name = local.event_hubs_capture.container_name
        storage_account_id  = data.azurerm_storage_account.shared.id
      }
    }
  }
}

resource "azurerm_eventhub_consumer_group" "main" {
  for_each = azurerm_eventhub.main

  name                = local.event_hubs.consumer_group
  namespace_name      = azurerm_eventhub_namespace.main[0].name
  eventhub_name       = each.value.name
  resource_group_name = azurerm_resource_group.main.name
}

resource "azurerm_eventhub_namespace_schema_group" "main" {
  count = local.event_hubs_enabled ? 1 : 0

  name                 = local.event_hubs.schema_group_name
  namespace_id         = azurerm_eventhub_namespace.main[0].id
  schema_compatibility = local.event_hubs.schema_compatibility
  schema_type          = "Avro"
}

resource "azurerm_eventhub_namespace_authorization_rule" "main" {
  count = local.event_hubs_enabled ? 1 : 0

  name                = local.event_hubs.authorization_rule_name
  namespace_name      = azurerm_eventhub_namespace.main[0].name
  resource_group_name = azurerm_resource_group.main.name
  listen              = true
  send                = true
  manage              = false
}

resource "azurerm_key_vault_secret" "event_hubs_jaas" {
  count = local.event_hubs_enabled ? 1 : 0

  name         = local.event_hubs.jaas_secret_name
  key_vault_id = local.keyvault_id
  value        = "org.apache.kafka.common.security.plain.PlainLoginModule required username=\"$ConnectionString\" password=\"${azurerm_eventhub_namespace_authorization_rule.main[0].primary_connection_string}\";"

  depends_on = [
    azurerm_role_assignment.terraform_keyvault_secrets_officer,
    azurerm_role_assignment.terraform_keyvault_secrets_officer_default,
  ]
}

resource "azurerm_role_assignment" "workload_event_hubs" {
  for_each = local.event_hubs_enabled ? toset(local.event_hubs.workload_role_definitions) : toset([])

  scope                = azurerm_eventhub_namespace.main[0].id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.workload.principal_id
}

# Publishers outside the cluster, such as a CI identity that sends test events, use an Entra ID
# token rather than the Kafka connection string. Each one may send to its listed hub only.
resource "azurerm_role_assignment" "event_hub_senders" {
  for_each = local.event_hubs_enabled ? local.event_hub_senders : {}

  scope                = azurerm_eventhub.main[each.value.hub].id
  role_definition_name = "Azure Event Hubs Data Sender"
  principal_id         = each.value.principal_id
}
