mock_provider "helm" {}
mock_provider "kubernetes" {}

run "example_targets_existing_cluster" {
  command = plan

  assert {
    condition     = output.namespace == "zipline-system" && output.release_name == "zipline-orchestration"
    error_message = "The example should install the Zipline release in the existing zipline-system namespace."
  }

  assert {
    condition     = output.ingress_load_balancer_target == ""
    error_message = "The example should leave the ingress endpoint under client management."
  }
}
