# The RSA key pair Polaris signs OAuth tokens with, for modules/zipline-orchestration
# (input polaris_token_broker). The private key lives in Terraform state. Installs
# that bring their own polaris-token-broker Secret do not call this module, and so
# do not need the tls provider.
resource "tls_private_key" "this" {
  algorithm = "RSA"
  rsa_bits  = 4096
}
