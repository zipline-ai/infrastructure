mock_provider "aws" {
  mock_data "aws_iam_policy_document" { defaults = { json = "{}" } }
  mock_data "aws_availability_zones" { defaults = { names = ["us-west-2a", "us-west-2b"] } }
  mock_data "aws_partition" { defaults = { partition = "aws" } }
  mock_data "aws_caller_identity" { defaults = { account_id = "123456789012" } }
}
mock_provider "helm" {}
mock_provider "kubernetes" {}
mock_provider "random" {}
mock_provider "tls" {}
mock_provider "cloudflare" {}

override_resource {
  target          = aws_secretsmanager_secret.polaris_engine_credential
  override_during = plan
  values          = { arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:test-polaris-engine-credential-AbCdEf" }
}

variables {
  orchestration = {
    deployment = { customer_name = "test", artifact_prefix = "s3://test-artifacts", zipline_version = "1.31.1" }
  }
  aws = {
    region           = "us-west-2"
    warehouse_bucket = "test-warehouse"
    redis            = { enabled = false }
  }
}

run "hub_and_eval_get_a_vault_ref_not_the_polaris_credential" {
  command = plan
  assert {
    condition = (
      !contains([for e in local.provider_context.hub_env : e.name], "OC_CREDENTIAL") &&
      !contains([for e in local.provider_context.eval_env : e.name], "OC_CREDENTIAL")
    )
    error_message = "The Hub and eval must not hold the Polaris credential itself."
  }
  assert {
    condition = (
      contains([for e in local.provider_context.hub_env : e.value if e.name == "OC_CREDENTIAL_VAULT_URI"], "arn:aws:secretsmanager:us-west-2:123456789012:secret:test-polaris-engine-credential-AbCdEf") &&
      contains([for e in local.provider_context.eval_env : e.value if e.name == "OC_CREDENTIAL_VAULT_URI"], "arn:aws:secretsmanager:us-west-2:123456789012:secret:test-polaris-engine-credential-AbCdEf")
    )
    error_message = "The Hub and eval must get OC_CREDENTIAL_VAULT_URI pointing at the pushed secret."
  }
  assert {
    condition     = local.provider_values.polaris.bootstrap.runtimeClient.pushToSecretStore.remoteKey == aws_secretsmanager_secret.polaris_engine_credential.name
    error_message = "The chart must push the credential to the Terraform-managed secret."
  }
  assert {
    condition     = aws_secretsmanager_secret.polaris_engine_credential.tags["managed-by"] == "external-secrets"
    error_message = "External Secrets only overwrites secrets tagged managed-by=external-secrets."
  }
}
