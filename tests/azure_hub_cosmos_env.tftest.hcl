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

override_module {
  target = module.zipline_orchestration
}

override_resource {
  target          = azurerm_key_vault_secret.polaris_engine_credential
  override_during = plan
  values = {
    versionless_id          = "https://test-kv.vault.azure.net/secrets/test-polaris-engine-credential"
    resource_versionless_id = "/subscriptions/0/resourceGroups/rg/providers/Microsoft.KeyVault/vaults/test-kv/secrets/test-polaris-engine-credential"
  }
}

override_resource {
  target          = azurerm_cosmosdb_account.fetcher
  override_during = plan
  values = {
    id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.DocumentDB/databaseAccounts/test-fetcher"
    endpoint = "https://test-fetcher.documents.azure.com:443/"
  }
}

variables {
  orchestration = {
    deployment = { customer_name = "test", artifact_prefix = "abfss://artifacts@test.dfs.core.windows.net/zipline/artifacts", zipline_version = "1.31.1", deploy_fetcher = true }
  }
  azure = {
    location                 = "eastus"
    storage_account_name     = "teststorage"
    warehouse_container_name = "warehouse"
    tenant_id                = "00000000-0000-0000-0000-000000000001"
  }
}

run "hub_gets_the_fetcher_cosmos_settings" {
  command = plan
  assert {
    condition = alltrue([
      for name in ["COSMOS_ENDPOINT", "COSMOS_DATABASE", "COSMOS_PREFERRED_REGIONS", "COSMOS_KEY"] :
      contains([for e in local.provider_context.hub_env : e.name], name)
    ])
    error_message = "The Hub forwards COSMOS_* to Spark jobs, so it must get the fetcher's Cosmos settings."
  }
  assert {
    condition     = contains([for e in local.provider_context.hub_env : e.value if e.name == "COSMOS_ENDPOINT"], "https://test-fetcher.documents.azure.com:443/")
    error_message = "The Hub must point at the fetcher Cosmos account."
  }
}

run "hub_has_no_cosmos_settings_without_the_fetcher" {
  command = plan
  variables {
    orchestration = {
      deployment = { customer_name = "test", artifact_prefix = "abfss://artifacts@test.dfs.core.windows.net/zipline/artifacts", zipline_version = "1.31.1" }
    }
  }
  assert {
    condition     = length([for e in local.provider_context.hub_env : e if startswith(e.name, "COSMOS_")]) == 0
    error_message = "Without a fetcher there is no Cosmos account to point the Hub at."
  }
}
