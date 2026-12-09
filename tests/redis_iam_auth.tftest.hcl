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
    deployment = { customer_name = "test", artifact_prefix = "s3://test-artifacts", zipline_version = "1.32.1" }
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
      iam_serverless = true
    }
  }
}

run "iam_auth_sends_the_provider_settings_and_no_password" {
  command = plan
  assert {
    condition = alltrue([for env in [local.provider_context.hub_env, local.provider_context.fetcher_env] : (
      contains([for e in env : e.value if e.name == "REDIS_CREDENTIALS_PROVIDER"], "ai.chronon.integrations.aws.ElastiCacheIamCredentialsProvider") &&
      contains([for e in env : e.value if e.name == "REDIS_USERNAME"], "zipline-user") &&
      contains([for e in env : e.value if e.name == "REDIS_IAM_CACHE_NAME"], "zipline-cache") &&
      contains([for e in env : e.value if e.name == "REDIS_IAM_SERVERLESS"], "true") &&
      !contains([for e in env : e.name], "REDIS_PASSWORD")
    )])
    error_message = "The Hub and fetcher must get the IAM provider settings and no password."
  }
  assert {
    condition = alltrue([
      for k in ["REDIS_CREDENTIALS_PROVIDER", "REDIS_USERNAME", "REDIS_IAM_CACHE_NAME", "REDIS_IAM_SERVERLESS"] : (
        contains(keys(jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_SPARK_ADMIN_CONF"]))), "spark.kubernetes.driverEnv.${k}") &&
        contains(keys(jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_SPARK_ADMIN_CONF"]))), "spark.executorEnv.${k}") &&
        contains(keys(jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_FLINK_ADMIN_CONF"]))), "containerized.master.env.${k}") &&
        contains(keys(jsondecode(one([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_FLINK_ADMIN_CONF"]))), "containerized.taskmanager.env.${k}")
      )
    ])
    error_message = "Spark drivers and executors, and Flink JobManagers and TaskManagers, must get the provider settings as env."
  }
  assert {
    condition     = toset(keys(aws_iam_role_policy.redis_iam_connect)) == toset(["orchestration", "spark", "flink"])
    error_message = "The Hub/fetcher, Spark and Flink roles must each be allowed to connect."
  }
  assert {
    condition = jsonencode(local.redis_iam_connect_resources) == jsonencode([
      "arn:aws:elasticache:us-west-2:123456789012:serverlesscache:zipline-cache",
      "arn:aws:elasticache:us-west-2:123456789012:user:zipline-user",
    ])
    error_message = "elasticache:Connect must name the serverless cache and the IAM user."
  }
}

run "password_auth_is_unchanged" {
  command = plan
  variables {
    aws = {
      region           = "us-west-2"
      warehouse_bucket = "test-warehouse"
      redis = {
        enabled             = true
        cluster_nodes       = "cache.example.com:6379"
        password_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:redis-AbCdEf"
      }
    }
  }
  assert {
    condition = (
      contains([for e in local.provider_context.fetcher_env : e.name], "REDIS_PASSWORD") &&
      !contains([for e in local.provider_context.fetcher_env : e.name], "REDIS_CREDENTIALS_PROVIDER") &&
      !contains([for e in local.provider_context.hub_env : e.name], "CRUCIBLE_FLINK_ADMIN_CONF") &&
      length(aws_iam_role_policy.redis_iam_connect) == 0
    )
    error_message = "Password auth must keep REDIS_PASSWORD and add no IAM settings."
  }
}

run "iam_auth_requires_an_existing_cluster" {
  command = plan
  variables {
    aws = {
      region           = "us-west-2"
      warehouse_bucket = "test-warehouse"
      redis = {
        enabled        = true
        auth           = "iam"
        iam_user_id    = "zipline-user"
        iam_cache_name = "zipline-cache"
      }
    }
  }
  expect_failures = [terraform_data.configuration_validation]
}
