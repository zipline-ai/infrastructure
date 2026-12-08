output "polaris_token_broker" {
  description = "Value for the polaris_token_broker input of modules/zipline-orchestration."
  sensitive   = true
  value = {
    private_key_pem = tls_private_key.this.private_key_pem_pkcs8
    public_key_pem  = tls_private_key.this.public_key_pem
  }
}
