mock_provider "helm" {}
mock_provider "kubernetes" {}

variables {
  polaris_token_broker = { existing_secret_name = "polaris-token-broker" }
}

run "ui_env_names_are_unique_last_wins" {
  command = plan
  variables {
    orchestration = {
      deployment = {
        customer_name   = "test"
        artifact_prefix = "gs://test/artifacts"
      }
      database = { host = "postgres" }
      secrets  = { external_secrets_enabled = false }
      ui_env   = [{ name = "LOG_PROVIDER", value = "loki" }]
    }
    provider_context = {
      metrics_provider = "gcp"
      ui_env = [
        { name = "METRICS_PROVIDER", value = "gcp" },
        { name = "LOG_PROVIDER", value = "gcp" },
      ]
    }
  }

  assert {
    condition     = length(local.ui_env) == length(distinct([for e in local.ui_env : e.name]))
    error_message = "UI env names must be unique."
  }
  assert {
    condition     = [for e in local.ui_env : e.value if e.name == "LOG_PROVIDER"] == ["loki"]
    error_message = "orchestration.ui_env must win over the provider's LOG_PROVIDER."
  }
}

run "hub_env_names_are_unique_last_wins" {
  command = plan
  variables {
    orchestration = {
      deployment = {
        customer_name   = "test"
        artifact_prefix = "s3://test/artifacts"
      }
      database = { host = "postgres" }
      secrets  = { external_secrets_enabled = false }
      hub = {
        env = [{ name = "DATABRICKS_CLIENT_ID", valueFrom = { secretKeyRef = { name = "databricks-sp-credentials", key = "client_id" } } }]
      }
    }
    provider_context = {
      hub_env = [
        { name = "DATABRICKS_CLIENT_ID", value = "from-provider" },
        { name = "EKS_CLUSTER_NAME", value = "test-eks" },
      ]
    }
  }

  assert {
    condition     = length(local.hub_env) == length(distinct([for e in local.hub_env : e.name]))
    error_message = "Hub env names must be unique, or Kubernetes cannot patch the Deployment when the list changes."
  }
  assert {
    condition     = [for e in local.hub_env : e.valueFrom.secretKeyRef.name if e.name == "DATABRICKS_CLIENT_ID"] == ["databricks-sp-credentials"]
    error_message = "orchestration.hub.env must win over the provider's entry of the same name."
  }
}
