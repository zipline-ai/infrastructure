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

# Only the root's own locals and resources are asserted here.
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

variables {
  orchestration = {
    deployment = { customer_name = "test", artifact_prefix = "abfss://artifacts@test.dfs.core.windows.net/zipline/artifacts", zipline_version = "1.31.1" }
  }
  azure = {
    location                 = "eastus"
    storage_account_name     = "teststorage"
    warehouse_container_name = "warehouse"
    tenant_id                = "00000000-0000-0000-0000-000000000001"
  }
}

run "hub_and_eval_get_a_vault_ref_to_the_pushed_polaris_credential" {
  command = plan
  assert {
    condition = (
      contains([for e in local.provider_context.hub_env : e.value if e.name == "OC_CREDENTIAL_VAULT_URI"], "https://test-kv.vault.azure.net/secrets/test-polaris-engine-credential") &&
      contains([for e in local.provider_context.eval_env : e.value if e.name == "OC_CREDENTIAL_VAULT_URI"], "https://test-kv.vault.azure.net/secrets/test-polaris-engine-credential")
    )
    error_message = "The Hub and eval must get OC_CREDENTIAL_VAULT_URI pointing at the pushed secret."
  }
  assert {
    condition     = local.provider_values.polaris.bootstrap.runtimeClient.pushToSecretStore.remoteKey == azurerm_key_vault_secret.polaris_engine_credential.name
    error_message = "The chart must push the credential to the Terraform-managed secret."
  }
  assert {
    condition     = azurerm_key_vault_secret.polaris_engine_credential.tags["managed-by"] == "external-secrets"
    error_message = "External Secrets only overwrites secrets tagged managed-by=external-secrets."
  }
  assert {
    condition = (
      azurerm_role_assignment.workload_polaris_engine_credential_officer.role_definition_name == "Key Vault Secrets Officer" &&
      azurerm_role_assignment.workload_polaris_engine_credential_officer.scope == "/subscriptions/0/resourceGroups/rg/providers/Microsoft.KeyVault/vaults/test-kv/secrets/test-polaris-engine-credential"
    )
    error_message = "External Secrets may write only this one secret."
  }
}
