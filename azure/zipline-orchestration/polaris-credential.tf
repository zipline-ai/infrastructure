# Jobs and eval read the Polaris engine credential from here through
# OC_CREDENTIAL_VAULT_URI, with the workload identity that already reads this vault,
# so a rotated credential reaches running jobs without the Hub holding it. The chart's
# PushSecret keeps the value in sync with the in-cluster Secret the Polaris bootstrap
# owns; Terraform only creates the secret, as Key Vault has no empty secrets.
resource "azurerm_key_vault_secret" "polaris_engine_credential" {
  name         = "${local.name_prefix}-polaris-engine-credential"
  value        = "pending-push-from-cluster"
  key_vault_id = local.keyvault_id

  # External Secrets refuses to overwrite a secret without this tag.
  tags = {
    "managed-by" = "external-secrets"
  }

  lifecycle {
    ignore_changes = [value]
  }

  depends_on = [azurerm_role_assignment.terraform_keyvault_secrets_officer]
}

# External Secrets runs as the workload identity, which can already read the whole
# vault; this lets it write this one secret only.
resource "azurerm_role_assignment" "workload_polaris_engine_credential_officer" {
  scope                = azurerm_key_vault_secret.polaris_engine_credential.resource_versionless_id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = azurerm_user_assigned_identity.workload.principal_id
}

locals {
  polaris_credential_env = {
    name  = "OC_CREDENTIAL_VAULT_URI"
    value = azurerm_key_vault_secret.polaris_engine_credential.versionless_id
  }
}
