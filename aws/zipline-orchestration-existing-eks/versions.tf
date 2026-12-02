terraform {
  # Early OpenTofu 1.11 releases can fail during Kubernetes and Helm planning.
  required_version = ">= 1.9.0, != 1.11.0, != 1.11.1, != 1.11.2, != 1.11.3"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = ">= 2.13.0, < 3.0.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.29.0"
    }
  }
}
