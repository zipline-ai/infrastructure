variable "orchestration" {
  description = "Shared Zipline orchestration install inputs consumed by modules/zipline-orchestration."
  type        = any

  validation {
    condition = (
      trimspace(try(var.orchestration.cost_tracking.cur_export_path, "")) == "" ||
      can(regex("^s3a?://[a-z0-9.-]+/.+", trimspace(var.orchestration.cost_tracking.cur_export_path)))
    )
    error_message = "orchestration.cost_tracking.cur_export_path must be s3://<bucket>/<prefix>/<export>/data."
  }

  validation {
    condition = (
      try(var.orchestration.cost_tracking.enabled, false) != true ||
      trimspace(try(var.orchestration.cost_tracking.cur_export_path, "")) != ""
    )
    error_message = "orchestration.cost_tracking.enabled = true requires cost_tracking.cur_export_path."
  }
}

variable "aws" {
  description = "AWS-specific orchestration wrapper inputs."
  type        = any

  validation {
    condition = alltrue([
      for key in [
        "region",
      ] : trimspace(tostring(try(var.aws[key], ""))) != ""
    ])
    error_message = "aws must include non-empty region."
  }

  validation {
    condition     = contains(["text", "json"], lower(trimspace(tostring(try(var.aws.log_format, "text")))))
    error_message = "aws.log_format must be \"text\" or \"json\"."
  }

  validation {
    condition     = !contains(keys(var.aws), "auth_secret_values")
    error_message = "aws.auth_secret_values is no longer supported. Store authentication values in AWS Secrets Manager and set aws.auth_secret_arn or orchestration.auth.secrets_arn."
  }

  validation {
    condition     = !contains(keys(var.aws), "databricks_client_secret")
    error_message = "aws.databricks_client_secret is no longer supported. Store both Databricks secrets outside Terraform and set aws.databricks_client_secret_arn and aws.databricks_credential_arn."
  }

  validation {
    condition = try(trimspace(var.aws.databricks_client_id), "") == "" || alltrue([
      for key in ["databricks_client_secret_arn", "databricks_credential_arn"] :
      can(regex("^arn:aws(-[a-z0-9]+)*:secretsmanager:[a-z]+(-[a-z0-9]+)+-[0-9]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.aws[key]))
    ])
    error_message = "Databricks requires valid AWS Secrets Manager ARNs in aws.databricks_client_secret_arn and aws.databricks_credential_arn when aws.databricks_client_id is set."
  }

  # vpc_id/primary_subnet_id/secondary_subnet_id are provisioned on the fly when
  # omitted (see network.tf); supply all three together to bring your own network.
  validation {
    condition = (
      length(compact([
        trimspace(tostring(try(var.aws.vpc_id, ""))),
        trimspace(tostring(try(var.aws.primary_subnet_id, ""))),
        trimspace(tostring(try(var.aws.secondary_subnet_id, ""))),
      ])) == 0
      ) || (
      trimspace(tostring(try(var.aws.vpc_id, ""))) != "" &&
      trimspace(tostring(try(var.aws.primary_subnet_id, ""))) != "" &&
      trimspace(tostring(try(var.aws.secondary_subnet_id, ""))) != ""
    )
    error_message = "Set aws.vpc_id, aws.primary_subnet_id, and aws.secondary_subnet_id together to use an existing network, or omit all three to have Terraform create one."
  }

}

resource "terraform_data" "configuration_validation" {
  input = {
    auth_enabled    = local.auth_enabled
    auth_secret_arn = local.auth_secret_arn
    redis_enabled   = local.redis.enabled
    redis_managed   = local.redis_managed
  }

  lifecycle {
    precondition {
      condition     = try(local.cloud_args.karpenter.version, null) == null
      error_message = "aws.karpenter.version was removed. Change the karpenter chart version in images.json instead."
    }

    precondition {
      condition     = !local.auth_enabled || can(regex("^arn:[a-z0-9-]+:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+$", local.auth_secret_arn))
      error_message = "When auth.enabled is true, set aws.auth_secret_arn or orchestration.auth.secrets_arn to a valid AWS Secrets Manager secret ARN."
    }

    precondition {
      condition     = !local.redis.enabled || local.redis_managed || trimspace(local.redis.password_secret_arn) == "" || startswith(trimspace(local.redis.password_secret_arn), "arn:")
      error_message = "aws.redis.password_secret_arn must be a Secrets Manager ARN when using an existing Redis cluster."
    }

    precondition {
      condition     = contains(["password", "iam"], local.redis.auth)
      error_message = "aws.redis.auth must be \"password\" or \"iam\"."
    }

    precondition {
      condition = !local.redis_iam || (
        !local.redis_managed && local.redis.use_ssl && trimspace(local.redis.password_secret_arn) == "" &&
        trimspace(local.redis.iam_user_id) != "" && trimspace(local.redis.iam_cache_name) != ""
      )
      error_message = "aws.redis.auth = \"iam\" needs an existing cluster (cluster_nodes), use_ssl = true, no password_secret_arn, and iam_user_id plus iam_cache_name."
    }

    precondition {
      condition     = !local.redis_managed || (local.redis.shards >= 1 && local.redis.replicas_per_shard >= 0)
      error_message = "Managed Redis requires aws.redis.shards >= 1 and aws.redis.replicas_per_shard >= 0."
    }
  }
}

module "zipline_orchestration" {
  source = "../../modules/zipline-orchestration"

  orchestration        = local.module_orchestration
  provider_context     = local.provider_context
  polaris_token_broker = module.polaris_token_broker_key.polaris_token_broker

  depends_on = [
    aws_eks_addon.aws_ebs_csi_driver,
    aws_eks_addon.vpc_cni,
    aws_eks_node_group.default,
    aws_iam_role_policy.orchestration_secrets,
    aws_iam_role_policy.fetcher_ooc,
    aws_iam_role_policy.redis_iam_connect,
    kubernetes_storage_class_v1.gp3,
    aws_secretsmanager_secret_version.redis,
    helm_release.aws_load_balancer_controller,
    helm_release.fluent_bit,
    helm_release.karpenter_nodepools,
    terraform_data.configuration_validation,
    terraform_data.controller_resource_cleanup,
  ]
}

# Generated here, not in modules/zipline-orchestration, so that installs bringing their own
# polaris-token-broker Secret need no tls provider.
module "polaris_token_broker_key" {
  source = "../../modules/zipline-polaris-token-broker-key"
}

moved {
  from = module.zipline_orchestration.tls_private_key.polaris_token_broker
  to   = module.polaris_token_broker_key.tls_private_key.this
}
