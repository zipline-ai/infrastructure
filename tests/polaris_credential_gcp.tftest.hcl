mock_provider "google" {
  mock_resource "google_service_account" {
    defaults = {
      name  = "projects/test-project/serviceAccounts/test@test-project.iam.gserviceaccount.com"
      email = "test@test-project.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_compute_network" {
    defaults = { self_link = "projects/test-project/global/networks/test-vpc" }
  }
}
mock_provider "google-beta" {}
mock_provider "helm" {}
mock_provider "kubernetes" {}
mock_provider "random" {}

# The orchestration module fails to plan under mocks on this root (eso_identity.tftest.hcl fails the
# same way on main); these assertions only cover the root's own locals and resources.
override_module {
  target = module.zipline_orchestration
}

override_resource {
  target          = google_secret_manager_secret.polaris_engine_credential
  override_during = plan
  values = {
    id        = "projects/test-project/secrets/test-polaris-engine-credential"
    secret_id = "test-polaris-engine-credential"
  }
}

variables {
  orchestration = {
    deployment = { customer_name = "test", artifact_prefix = "gs://test-artifacts", zipline_version = "1.31.1" }
  }
  gcp = {
    project_id       = "test-project"
    region           = "us-central1"
    warehouse_bucket = "test-warehouse"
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
      contains([for e in local.provider_context.hub_env : e.value if e.name == "OC_CREDENTIAL_VAULT_URI"], "projects/test-project/secrets/test-polaris-engine-credential") &&
      contains([for e in local.provider_context.eval_env : e.value if e.name == "OC_CREDENTIAL_VAULT_URI"], "projects/test-project/secrets/test-polaris-engine-credential")
    )
    error_message = "The Hub and eval must get OC_CREDENTIAL_VAULT_URI pointing at the pushed secret."
  }
  assert {
    condition     = local.provider_values.polaris.bootstrap.runtimeClient.pushToSecretStore.remoteKey == "test-polaris-engine-credential"
    error_message = "The chart must push the credential to the Terraform-managed secret."
  }
  assert {
    condition     = local.provider_values.polaris.bootstrap.runtimeClient.pushToSecretStore.metadata.kind == "PushSecretMetadata"
    error_message = "The push must carry the secret's labels so External Secrets has nothing to update."
  }
  assert {
    condition     = google_secret_manager_secret.polaris_engine_credential.labels["managed-by"] == "external-secrets"
    error_message = "External Secrets only overwrites secrets labeled managed-by=external-secrets."
  }
  assert {
    condition     = toset(keys(google_secret_manager_secret_iam_member.polaris_engine_credential_readers)) == toset(["spark", "flink", "orchestration"])
    error_message = "Spark, Flink and the orchestration account eval runs as must be able to read the secret."
  }
}
