# Generated here, not in modules/zipline-orchestration, so that installs bringing their own
# polaris-token-broker Secret need no tls provider.
module "polaris_token_broker_key" {
  source = "../../modules/zipline-polaris-token-broker-key"
}

moved {
  from = module.zipline_orchestration.tls_private_key.polaris_token_broker
  to   = module.polaris_token_broker_key.tls_private_key.this
}

module "zipline_orchestration" {
  source = "../../modules/zipline-orchestration"

  orchestration        = var.orchestration
  polaris_token_broker = module.polaris_token_broker_key.polaris_token_broker
}
