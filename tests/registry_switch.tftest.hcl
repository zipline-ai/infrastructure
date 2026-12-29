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
    deployment = { customer_name = "test", artifact_prefix = "s3://test-artifacts", zipline_version = "1.31.1" }
  }
  aws = {
    region           = "us-west-2"
    warehouse_bucket = "test-warehouse"
    redis            = { enabled = false }
  }
}

run "public_sources_by_default" {
  command = plan
  assert {
    condition     = helm_release.karpenter[0].repository == null && endswith(helm_release.karpenter[0].chart, "/charts/karpenter") && fileexists("${helm_release.karpenter[0].chart}/Chart.yaml") && helm_release.karpenter[0].version == "1.13.0"
    error_message = "Without a registry Karpenter must come from this repository's charts/karpenter."
  }
  assert {
    condition     = helm_release.aws_load_balancer_controller.chart == "https://aws.github.io/eks-charts/aws-load-balancer-controller-1.7.1.tgz" && helm_release.aws_load_balancer_controller.values == null
    error_message = "Without a registry the load balancer controller must come from its images.json URL with no image values."
  }
  assert {
    condition     = length(helm_release.fluent_bit.values) == 1 && length(data.aws_ecr_authorization_token.registry) == 0
    error_message = "Without a registry fluent-bit must get no image values and no ECR token is requested."
  }
}

run "registry" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, { registry = "123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline" })
  }
  assert {
    condition     = helm_release.karpenter[0].repository == "oci://123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline/charts" && yamldecode(helm_release.karpenter[0].values[1]).controller.image.repository == "123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline/karpenter/controller"
    error_message = "With a registry Karpenter must come from <registry>/charts and use the registry image."
  }
  assert {
    condition     = yamldecode(helm_release.aws_load_balancer_controller.values[0]).image.repository == "123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline/eks/aws-load-balancer-controller" && yamldecode(helm_release.fluent_bit.values[1]).image.repository == "123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline/fluent/fluent-bit"
    error_message = "The load balancer controller and fluent-bit images must come from the registry."
  }
  assert {
    condition     = local.hub_image == "123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline/ziplineai/hub-aws" && contains([for e in local.provider_context.hub_env : e.value if e.name == "CRUCIBLE_FLINK_JAR_DOWNLOAD_IMAGE"], "123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline/amazon/aws-cli:2.34.45")
    error_message = "The Hub image and its Flink jar download image must come from the registry."
  }
  assert {
    condition     = length(data.aws_ecr_authorization_token.registry) == 1
    error_message = "An ECR registry must get an authorization token for Helm."
  }
}

run "ecr_other_region_rejected" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, { registry = "123456789012.dkr.ecr.us-east-1.amazonaws.com/zipline" })
  }
  expect_failures = [data.aws_ecr_authorization_token.registry]
}

run "karpenter_version_rejected" {
  command = plan
  variables {
    aws = merge(var.aws, { karpenter = { version = "1.12.0" } })
  }
  expect_failures = [terraform_data.configuration_validation]
}
