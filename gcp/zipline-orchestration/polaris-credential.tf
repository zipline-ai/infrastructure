# Spark and Flink jobs read the Polaris engine credential from here through
# OC_CREDENTIAL_VAULT_URI, with their own Workload Identity, so the Hub never fills
# it into job specs and a rotated credential reaches running jobs. The chart's
# PushSecret keeps it in sync with the in-cluster Secret the Polaris bootstrap owns.
resource "google_secret_manager_secret" "polaris_engine_credential" {
  secret_id = "${local.name_prefix}-polaris-engine-credential"

  # External Secrets refuses to overwrite a secret without this label.
  labels = {
    "managed-by" = "external-secrets"
  }

  replication {
    auto {
      dynamic "customer_managed_encryption" {
        for_each = local.cloud_args.cmek_key_id != "" ? [1] : []
        content {
          kms_key_name = local.cloud_args.cmek_key_id
        }
      }
    }
  }

  depends_on = [google_project_service.required]
}

# External Secrets reads the secret's metadata, compares the current version and adds a new
# one on each change; secretVersionManager alone lacks secretmanager.secrets.get.
resource "google_secret_manager_secret_iam_member" "polaris_engine_credential_eso" {
  for_each = toset([
    "roles/secretmanager.viewer",
    "roles/secretmanager.secretVersionManager",
    "roles/secretmanager.secretAccessor",
  ])

  secret_id = google_secret_manager_secret.polaris_engine_credential.id
  role      = each.value
  member    = "serviceAccount:${google_service_account.external_secrets.email}"
}

resource "google_secret_manager_secret_iam_member" "polaris_engine_credential_readers" {
  for_each = {
    spark = google_service_account.spark.email
    flink = google_service_account.flink.email
    eval  = google_service_account.eval.email
  }

  secret_id = google_secret_manager_secret.polaris_engine_credential.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${each.value}"
}
