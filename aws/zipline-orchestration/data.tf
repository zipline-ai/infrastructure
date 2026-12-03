data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

data "aws_ecr_authorization_token" "registry" {
  count       = length(local.registry_ecr) > 0 ? 1 : 0
  registry_id = local.registry_ecr[0][0]

  lifecycle {
    precondition {
      condition     = local.registry_ecr[0][1] == local.cloud_args.region
      error_message = "orchestration.registry must be an ECR registry in the stack's region (aws.region)."
    }
  }
}
