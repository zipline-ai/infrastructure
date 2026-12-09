variable "chart_path" {
  description = "Path to the zipline-orchestration chart. Defaults to the repository-level charts/zipline-orchestration directory."
  type        = string
  default     = ""
}

variable "orchestration" {
  description = "Shared Zipline orchestration install inputs. Cloud wrappers pass this object through as the common interface."
  type        = any

  validation {
    condition = (
      try(var.orchestration.agents.enable, false) == true ||
      try(var.orchestration.agents.enable, false) == false
    )
    error_message = "orchestration.agents.enable must be a boolean."
  }

  validation {
    condition = (
      try(var.orchestration.data_explorer.enabled, false) == true ||
      try(var.orchestration.data_explorer.enabled, false) == false
    )
    error_message = "orchestration.data_explorer.enabled must be a boolean."
  }
}

variable "provider_context" {
  description = "Cloud wrapper values merged into orchestration before rendering shared Kubernetes resources."
  type        = any
  default     = {}
}

variable "polaris_token_broker" {
  description = <<-EOT
    RSA key pair Polaris signs OAuth tokens with. Set private_key_pem (PKCS#8) and public_key_pem
    (X.509 SubjectPublicKeyInfo), for example from modules/zipline-polaris-token-broker-key, and this
    module stores them in the polaris-token-broker Secret. Or set existing_secret_name to a Secret in
    the install namespace that already holds private.pem and public.pem; this module then creates no Secret.
  EOT
  type = object({
    existing_secret_name = optional(string, "")
    private_key_pem      = optional(string, "")
    public_key_pem       = optional(string, "")
  })

  validation {
    condition = (
      (var.polaris_token_broker.existing_secret_name != "") !=
      (var.polaris_token_broker.private_key_pem != "" && var.polaris_token_broker.public_key_pem != "")
    )
    error_message = "Set polaris_token_broker.existing_secret_name, or both polaris_token_broker.private_key_pem and public_key_pem (modules/zipline-polaris-token-broker-key outputs them), not both."
  }
}
