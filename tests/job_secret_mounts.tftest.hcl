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

variables {
  orchestration = {
    deployment = { customer_name = "test", artifact_prefix = "s3://test-artifacts", zipline_version = "1.32.2" }
    compute    = { job_secrets = ["polaris-client-credentials", "kafka-credentials"] }
  }
  aws = {
    region           = "us-west-2"
    warehouse_bucket = "test-warehouse"
    redis = {
      enabled        = true
      cluster_nodes  = "cache.example.com:6379"
      auth           = "iam"
      iam_user_id    = "zipline-user"
      iam_cache_name = "zipline-cache"
    }
  }
}

run "job_secrets_are_mounted_on_spark_and_flink_pods" {
  command = plan
  assert {
    condition = alltrue([
      for s in ["polaris-client-credentials", "kafka-credentials"] : (
        jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_SPARK_ADMIN_CONF"]))["spark.kubernetes.driver.secrets.${s}"] == "/mnt/secrets/${s}" &&
        jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_SPARK_ADMIN_CONF"]))["spark.kubernetes.executor.secrets.${s}"] == "/mnt/secrets/${s}"
      )
    ])
    error_message = "Each job Secret must be mounted whole at /mnt/secrets/<name> on Spark drivers and executors."
  }
  assert {
    condition     = jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_FLINK_ADMIN_CONF"]))["kubernetes.secrets"] == "polaris-client-credentials:/mnt/secrets/polaris-client-credentials,kafka-credentials:/mnt/secrets/kafka-credentials"
    error_message = "Each job Secret must be mounted whole at /mnt/secrets/<name> on Flink JobManagers and TaskManagers."
  }
  assert {
    condition = (
      jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_SPARK_ADMIN_CONF"]))["spark.kubernetes.driverEnv.REDIS_USERNAME"] == "zipline-user" &&
      jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_FLINK_ADMIN_CONF"]))["containerized.master.env.REDIS_USERNAME"] == "zipline-user"
    )
    error_message = "Secret mounts must merge with the Redis settings in the same admin confs."
  }
}

run "no_job_secrets_adds_no_mounts" {
  command = plan
  variables {
    orchestration = {
      deployment = { customer_name = "test", artifact_prefix = "s3://test-artifacts", zipline_version = "1.32.2" }
    }
    aws = {
      region           = "us-west-2"
      warehouse_bucket = "test-warehouse"
      redis            = { enabled = false }
    }
  }
  assert {
    condition     = !anytrue([for e in local.provider_context.hub_env : contains(["CRUCIBLE_SPARK_ADMIN_CONF", "CRUCIBLE_FLINK_ADMIN_CONF"], e.name)])
    error_message = "Without job Secrets or Redis settings, no admin conf is added."
  }
}
