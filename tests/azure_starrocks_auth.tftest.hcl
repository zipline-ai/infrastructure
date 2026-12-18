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

# Only the root's own locals and role assignments are asserted here.
override_module {
  target = module.zipline_orchestration
}

override_resource {
  target          = azurerm_user_assigned_identity.workload
  override_during = plan
  values = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/test-workload-identity"
    client_id    = "33333333-3333-3333-3333-333333333333"
    principal_id = "44444444-4444-4444-4444-444444444444"
  }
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

run "kubelet_storage_role_skipped_when_data_explorer_disabled" {
  command = plan
  assert {
    condition     = length(azurerm_role_assignment.starrocks_kubelet_storage) == 0
    error_message = "The kubelet identity should not get warehouse storage access unless Data Explorer (StarRocks) is enabled."
  }
}

run "starrocks_uses_kubelet_for_storage_volume_and_workload_identity_for_polaris" {
  command = plan
  variables {
    orchestration = {
      deployment    = { customer_name = "test", artifact_prefix = "abfss://zipline-test-artifacts@teststorage.dfs.core.windows.net/zipline/artifacts", zipline_version = "nightly" }
      data_explorer = { enabled = true }
    }
    azure = {
      location                 = "westus2"
      storage_account_name     = "teststorage"
      tenant_id                = "00000000-0000-0000-0000-000000000001"
      warehouse_container_name = "warehouse"
    }
  }
  assert {
    condition = (
      local.provider_values.starrocks.feConfig.azure_adls2_oauth2_client_id == local.kubelet_identity_client_id &&
      local.provider_values.starrocks.feConfig.azure_adls2_oauth2_client_id != local.workload_identity_client_id
    )
    error_message = "StarRocks shared-data builtin_storage_volume uses IMDS on CN nodes, so it must use the AKS kubelet identity client ID rather than the pod workload identity."
  }
  assert {
    condition     = local.provider_values.starrocks.polarisCatalog.vendedCredentials == false
    error_message = "Azure must disable Polaris vended credentials so HadoopFileIO does not cache an expiring 1-hour SAS token."
  }
  assert {
    condition = (
      local.provider_values.starrocks.polarisCatalog.extraProperties["azure.adls2.oauth2_token_file"] == "/var/run/secrets/azure/tokens/azure-identity-token" &&
      local.provider_values.starrocks.polarisCatalog.extraProperties["azure.adls2.oauth2_client_id"] == "33333333-3333-3333-3333-333333333333" &&
      local.provider_values.starrocks.polarisCatalog.extraProperties["azure.adls2.oauth2_tenant_id"] == "00000000-0000-0000-0000-000000000001"
    )
    error_message = "StarRocks Polaris catalog must authenticate to ADLS2 via AKS Workload Identity token file."
  }
  assert {
    condition = (
      length(azurerm_role_assignment.starrocks_kubelet_storage) == 1 &&
      azurerm_role_assignment.starrocks_kubelet_storage[0].principal_id == local.kubelet_identity_object_id &&
      azurerm_role_assignment.starrocks_kubelet_storage[0].role_definition_name == "Storage Blob Data Contributor" &&
      azurerm_role_assignment.starrocks_kubelet_storage[0].scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/teststorage/blobServices/default/containers/warehouse"
    )
    error_message = "Enabling Data Explorer on Azure must grant the AKS kubelet identity Storage Blob Data Contributor on the warehouse container."
  }
}
