locals {
  images_file = jsondecode(file("${path.module}/../../images.json"))
  charts      = local.images_file.common.charts
  images      = local.images_file.common.images
  registry    = trimsuffix(trimspace(var.registry), "/")

  # Same layout `zipline admin install --images-file` writes: charts under
  # charts/<name>, images under their source path without the source host.
  chart_sources = {
    for name, chart in local.charts : name => (
      local.registry != "" ? { repository = "oci://${local.registry}/charts", chart = name } :
      can(chart.path) ? { repository = null, chart = "${path.module}/../../${chart.path}" } :
      startswith(chart.url, "oci://") ? { repository = regex("^(.*)/[^/]+$", chart.url)[0], chart = regex("[^/]+$", chart.url) } :
      { repository = null, chart = replace(chart.url, "{version}", chart.version) }
    )
  }
  registry_images = {
    for name, image in local.images : name => {
      repository = "${local.registry}/${regex("^[^/]+/(.+)$", image.source)[0]}"
      tag        = image.tag
    }
  }
  registry_values = {
    external_secrets_operator = {
      image          = local.registry_images["external-secrets"]
      webhook        = { image = local.registry_images["external-secrets"] }
      certController = { image = local.registry_images["external-secrets"] }
    }
    cert_manager = {
      image           = local.registry_images["cert-manager-controller"]
      webhook         = { image = local.registry_images["cert-manager-webhook"] }
      cainjector      = { image = local.registry_images["cert-manager-cainjector"] }
      acmesolver      = { image = local.registry_images["cert-manager-acmesolver"] }
      startupapicheck = { image = local.registry_images["cert-manager-ctl"] }
    }
    opentelemetry_operator = {
      manager       = { image = local.registry_images["opentelemetry-operator"] }
      kubeRBACProxy = { image = local.registry_images["kube-rbac-proxy"] }
    }
    flink_operator   = { image = local.registry_images["flink-operator"] }
    kuberay_operator = { image = local.registry_images["kuberay-operator"] }
    metrics_server   = { image = local.registry_images["metrics-server"] }
  }
  # Before caller values so explicitly set images still win.
  registry_value_files = local.registry == "" ? {} : { for key, value in local.registry_values : key => [yamlencode(value)] }
  external_secrets_operator_values = merge({
    installCRDs = true
  }, var.external_secrets_operator_values)

  cert_manager_values = merge({
    installCRDs = true
  }, var.cert_manager_values)

  flink_operator_values = merge({
    webhook = {
      create = false
    }
    podSecurityContext = {
      runAsUser      = 9999
      runAsGroup     = 9999
      runAsNonRoot   = true
      seccompProfile = { type = "RuntimeDefault" }
    }
    operatorSecurityContext = {
      allowPrivilegeEscalation = false
      capabilities             = { drop = ["ALL"] }
    }
    defaultConfiguration = {
      "flink-conf.yaml" = "kubernetes.operator.jm-deployment.shutdown-ttl: 5 m\n"
    }
  }, var.flink_operator_values)

  kuberay_operator_values = merge({
    replicas          = 2
    priorityClassName = "system-cluster-critical"
    resources = {
      limits   = { cpu = "500m", memory = "512Mi" }
      requests = { cpu = "100m", memory = "256Mi" }
    }
    reconcileConcurrency = 5
    metrics = {
      enabled        = true
      serviceMonitor = { enabled = false } # flip when Prom Operator lands
    }
    env = [
      { name = "ENABLE_PROBES_INJECTION", value = "true" },
      { name = "ENABLE_INIT_CONTAINER_INJECTION", value = "true" },
    ]
  }, var.kuberay_operator_values)
}

resource "helm_release" "external_secrets_operator" {
  count = var.install_external_secrets_operator ? 1 : 0

  name             = "external-secrets"
  repository       = local.chart_sources["external-secrets"].repository
  chart            = local.chart_sources["external-secrets"].chart
  namespace        = var.namespace
  create_namespace = false
  version          = local.charts["external-secrets"].version

  values = concat(try(local.registry_value_files.external_secrets_operator, []), [yamlencode(local.external_secrets_operator_values)])
}

resource "helm_release" "cert_manager" {
  count = var.install_cert_manager ? 1 : 0

  name             = "cert-manager"
  repository       = local.chart_sources["cert-manager"].repository
  chart            = local.chart_sources["cert-manager"].chart
  namespace        = var.namespace
  version          = local.charts["cert-manager"].version
  create_namespace = false

  values = concat(try(local.registry_value_files.cert_manager, []), [yamlencode(local.cert_manager_values)])
}

resource "helm_release" "opentelemetry_operator" {
  count = var.install_opentelemetry_operator ? 1 : 0

  name             = "opentelemetry-operator"
  repository       = local.chart_sources["opentelemetry-operator"].repository
  chart            = local.chart_sources["opentelemetry-operator"].chart
  namespace        = var.namespace
  version          = local.charts["opentelemetry-operator"].version
  create_namespace = false

  values = concat(try(local.registry_value_files.opentelemetry_operator, []), [yamlencode(var.opentelemetry_operator_values)])

  depends_on = [helm_release.cert_manager]
}

resource "helm_release" "flink_operator" {
  count = var.install_flink_operator ? 1 : 0

  name             = "flink-kubernetes-operator"
  repository       = local.chart_sources["flink-kubernetes-operator"].repository
  chart            = local.chart_sources["flink-kubernetes-operator"].chart
  namespace        = var.namespace
  version          = local.charts["flink-kubernetes-operator"].version
  create_namespace = false

  values = concat(try(local.registry_value_files.flink_operator, []), [yamlencode(local.flink_operator_values)])
}

resource "helm_release" "kuberay_operator" {
  count = var.install_kuberay_operator ? 1 : 0

  name             = "kuberay-operator"
  repository       = local.chart_sources["kuberay-operator"].repository
  chart            = local.chart_sources["kuberay-operator"].chart
  namespace        = var.namespace
  create_namespace = false
  version          = local.charts["kuberay-operator"].version
  skip_crds        = var.kuberay_operator_skip_crds

  values = concat(try(local.registry_value_files.kuberay_operator, []), [yamlencode(local.kuberay_operator_values)])
}

resource "helm_release" "metrics_server" {
  count = var.install_metrics_server ? 1 : 0

  name       = "metrics-server"
  repository = local.chart_sources["metrics-server"].repository
  chart      = local.chart_sources["metrics-server"].chart
  namespace  = "kube-system"
  version    = local.charts["metrics-server"].version

  values = concat(try(local.registry_value_files.metrics_server, []), [yamlencode(var.metrics_server_values)])
}
