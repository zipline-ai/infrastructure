locals {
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
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  namespace        = var.namespace
  create_namespace = false
  version          = var.external_secrets_operator_version

  values = [yamlencode(local.external_secrets_operator_values)]
}

resource "helm_release" "cert_manager" {
  count = var.install_cert_manager ? 1 : 0

  name             = "cert-manager"
  repository       = "https://charts.jetstack.io"
  chart            = "cert-manager"
  namespace        = var.namespace
  version          = var.cert_manager_version
  create_namespace = false

  values = [yamlencode(local.cert_manager_values)]
}

resource "helm_release" "opentelemetry_operator" {
  count = var.install_opentelemetry_operator ? 1 : 0

  name             = "opentelemetry-operator"
  repository       = "https://open-telemetry.github.io/opentelemetry-helm-charts"
  chart            = "opentelemetry-operator"
  namespace        = var.namespace
  version          = var.opentelemetry_operator_version
  create_namespace = false

  values = [yamlencode(var.opentelemetry_operator_values)]

  depends_on = [helm_release.cert_manager]
}

resource "helm_release" "flink_operator" {
  count = var.install_flink_operator ? 1 : 0

  name             = "flink-kubernetes-operator"
  repository       = "https://archive.apache.org/dist/flink/flink-kubernetes-operator-${var.flink_operator_version}/"
  chart            = "flink-kubernetes-operator"
  namespace        = var.namespace
  version          = var.flink_operator_version
  create_namespace = false

  values = [yamlencode(local.flink_operator_values)]
}

resource "helm_release" "kuberay_operator" {
  count = var.install_kuberay_operator ? 1 : 0

  name             = "kuberay-operator"
  repository       = "https://ray-project.github.io/kuberay-helm/"
  chart            = "kuberay-operator"
  namespace        = var.namespace
  create_namespace = false
  version          = var.kuberay_operator_version
  skip_crds        = var.kuberay_operator_skip_crds

  values = [yamlencode(local.kuberay_operator_values)]
}

resource "helm_release" "metrics_server" {
  count = var.install_metrics_server ? 1 : 0

  name       = "metrics-server"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  namespace  = "kube-system"
  version    = var.metrics_server_version

  values = [yamlencode(merge({
    args = [
      "--kubelet-preferred-address-types=InternalIP,Hostname,InternalDNS,ExternalDNS,ExternalIP",
      "--kubelet-insecure-tls",
    ]
  }, var.metrics_server_values))]
}
