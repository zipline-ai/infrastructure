provider "aws" {
  region = local.cloud_args.region
}

provider "kubernetes" {
  host                   = aws_eks_cluster.main.endpoint
  cluster_ca_certificate = base64decode(aws_eks_cluster.main.certificate_authority[0].data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", aws_eks_cluster.main.name, "--region", local.cloud_args.region]
  }
}

provider "helm" {
  # Other registries use the operator's `helm registry login` credentials.
  dynamic "registry" {
    for_each = data.aws_ecr_authorization_token.registry
    content {
      url      = "oci://${local.registry_host}"
      username = registry.value.user_name
      password = registry.value.password
    }
  }

  kubernetes {
    host                   = aws_eks_cluster.main.endpoint
    cluster_ca_certificate = base64decode(aws_eks_cluster.main.certificate_authority[0].data)

    exec {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", aws_eks_cluster.main.name, "--region", local.cloud_args.region]
    }
  }
}
