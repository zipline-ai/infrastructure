mock_provider "helm" {}

variables {
  namespace                         = "zipline-system"
  install_external_secrets_operator = true
  install_opentelemetry_operator    = true
}

run "public_sources_by_default" {
  command = plan

  assert {
    condition     = helm_release.cert_manager[0].repository == null && helm_release.cert_manager[0].chart == "https://charts.jetstack.io/charts/cert-manager-v1.13.3.tgz"
    error_message = "Without a registry charts must come from their images.json URLs."
  }
  assert {
    condition     = helm_release.flink_operator[0].repository == null && endswith(helm_release.flink_operator[0].chart, "/charts/flink-kubernetes-operator") && fileexists("${helm_release.flink_operator[0].chart}/Chart.yaml")
    error_message = "Without a registry the Flink operator must come from this repository's charts/flink-kubernetes-operator."
  }
  assert {
    condition     = helm_release.flink_operator[0].version == "1.14.0" && length(helm_release.flink_operator[0].values) == 1
    error_message = "Without a registry no image values may be added."
  }
}

run "registry_rewrites_charts_and_images" {
  command = plan
  variables {
    registry = "registry.example.com/zipline"
  }

  assert {
    condition = alltrue([
      for release in [
        helm_release.external_secrets_operator[0], helm_release.cert_manager[0], helm_release.opentelemetry_operator[0],
        helm_release.flink_operator[0], helm_release.kuberay_operator[0], helm_release.metrics_server[0],
      ] : release.repository == "oci://registry.example.com/zipline/charts" && release.chart == release.name
    ])
    error_message = "Every add-on chart must come from <registry>/charts/<name>."
  }
  assert {
    condition = (
      yamldecode(helm_release.cert_manager[0].values[0]).acmesolver.image.repository == "registry.example.com/zipline/jetstack/cert-manager-acmesolver" &&
      yamldecode(helm_release.external_secrets_operator[0].values[0]).certController.image.repository == "registry.example.com/zipline/external-secrets/external-secrets" &&
      yamldecode(helm_release.flink_operator[0].values[0]).image.tag == "f504138" &&
      yamldecode(helm_release.metrics_server[0].values[0]).image.repository == "registry.example.com/zipline/metrics-server/metrics-server"
    )
    error_message = "Add-on images must come from the registry."
  }
  assert {
    condition     = yamldecode(helm_release.flink_operator[0].values[1]).webhook.create == false
    error_message = "Module values must still apply after the registry values."
  }
}
