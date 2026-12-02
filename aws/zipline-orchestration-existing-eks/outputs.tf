output "namespace" {
  description = "Namespace containing the Zipline release."
  value       = module.zipline_orchestration.namespace
}

output "release_name" {
  description = "Zipline Helm release name."
  value       = module.zipline_orchestration.release_name
}

output "ingress_load_balancer_target" {
  description = "DNS target for the bundled ingress controller. Empty when using an external controller."
  value       = module.zipline_orchestration.ingress_load_balancer_target
}
