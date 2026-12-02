variable "kubeconfig_path" {
  description = "Path to the kubeconfig for the existing EKS cluster."
  type        = string
  default     = "~/.kube/config"
}

variable "kubeconfig_context" {
  description = "Explicit kubeconfig context to use for both Kubernetes and Helm."
  type        = string
  nullable    = false

  validation {
    condition     = trimspace(var.kubeconfig_context) != ""
    error_message = "Set kubeconfig_context to the existing EKS cluster context."
  }
}

variable "orchestration" {
  description = "Inputs for the shared Zipline orchestration module, including existing service endpoints and workload identities."
  type        = any
  nullable    = false
}
