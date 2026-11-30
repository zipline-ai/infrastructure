mock_provider "helm" {}

run "override_image_without_resetting_args" {
  command = plan

  variables {
    namespace = "zipline-system"
    metrics_server_values = {
      image = { repository = "registry.example.com/metrics-server" }
    }
  }

  assert {
    condition = (
      yamldecode(helm_release.metrics_server[0].values[0]).image.repository == "registry.example.com/metrics-server" &&
      contains(yamldecode(helm_release.metrics_server[0].values[0]).args, "--kubelet-insecure-tls")
    )
    error_message = "The Metrics Server image override must preserve its default kubelet arguments."
  }
}
