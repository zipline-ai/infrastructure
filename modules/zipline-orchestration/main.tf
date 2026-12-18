locals {
  # Relative path (NOT abspath): abspath() bakes in a machine-specific absolute
  # path that flip-flops in the plan per applier. path.module is relative, so
  # this stored value is identical on every machine (matches infra-aws-prod).
  chart_path  = var.chart_path == "" ? "${path.module}/../../charts/zipline-orchestration" : var.chart_path
  chart_files = sort(fileset(local.chart_path, "**"))

  orchestration_input        = var.orchestration
  provider_context           = var.provider_context
  provider_compute           = try(local.provider_context.compute, {})
  provider_secrets           = try(local.provider_context.secrets, {})
  provider_database          = try(local.provider_context.database, {})
  provider_prometheus        = try(local.provider_context.prometheus, {})
  orchestration_compute      = try(local.orchestration_input.compute, {})
  orchestration_secrets      = try(local.orchestration_input.secrets, {})
  orchestration_database     = try(local.orchestration_input.database, {})
  orchestration_prometheus   = try(local.orchestration_input.prometheus, {})
  orchestration_image_secret = try(local.orchestration_input.image_pull_secret, {})
  orchestration_ingress      = try(local.orchestration_input.ingress, {})
  orchestration_addons       = try(local.orchestration_input.addons, {})

  orchestration = merge(local.orchestration_input, {
    hub = merge(
      try(local.orchestration_input.hub, {}),
      try(local.provider_context.hub, {}),
    )
    eval = merge(
      try(local.orchestration_input.eval, {}),
      try(local.provider_context.eval, {}),
    )
    database = merge(
      local.orchestration_database,
      local.provider_database,
    )
    prometheus = merge(
      local.orchestration_prometheus,
      local.provider_prometheus,
    )
    metrics_provider = try(local.provider_context.metrics_provider, try(local.orchestration_input.metrics_provider, ""))
    compute = merge(local.orchestration_compute, local.provider_compute, {
      service_account = merge(
        try(local.orchestration_compute.service_account, {}),
        try(local.provider_compute.service_account, {}),
      )
      spark_defaults = merge(
        try(local.orchestration_compute.spark_defaults, {}),
        try(local.provider_compute.spark_defaults, {}),
      )
      flink_defaults = merge(
        try(local.orchestration_compute.flink_defaults, {}),
        try(local.provider_compute.flink_defaults, {}),
      )
      history_server_options = concat(
        try(local.provider_compute.history_server_options, []),
        try(local.orchestration_compute.history_server_options, []),
      )
    })
    image_pull_secret = merge(
      try(local.provider_context.image_pull_secret, {}),
      local.orchestration_image_secret,
    )
    ingress = merge(
      try(local.provider_context.ingress, {}),
      local.orchestration_ingress,
    )
    addons = merge(
      local.orchestration_addons,
      try(local.provider_context.addons, {}),
    )
    secrets = merge(local.orchestration_secrets, local.provider_secrets, {
      secret_store = merge(
        try(local.provider_secrets.secret_store, {}),
        try(local.orchestration_secrets.secret_store, {}),
      )
      database_remote_refs = merge(
        try(local.provider_secrets.database_remote_refs, {}),
        try(local.orchestration_secrets.database_remote_refs, {}),
      )
      auth_remote_refs = merge(
        try(local.provider_secrets.auth_remote_refs, {}),
        try(local.orchestration_secrets.auth_remote_refs, {}),
      )
      extra_external_secrets = concat(
        try(local.orchestration_secrets.extra_external_secrets, []),
        try(local.provider_secrets.extra_external_secrets, []),
      )
    })
    provider_service_account_annotations = try(local.provider_context.service_account_annotations, try(local.orchestration_input.provider_service_account_annotations, {}))
    provider_runtime_env                 = try(local.provider_context.runtime_env, try(local.orchestration_input.provider_runtime_env, []))
    provider_hub_env                     = try(local.provider_context.hub_env, try(local.orchestration_input.provider_hub_env, []))
    provider_ui_env                      = try(local.provider_context.ui_env, try(local.orchestration_input.provider_ui_env, []))
    provider_fetcher_env                 = try(local.provider_context.fetcher_env, try(local.orchestration_input.provider_fetcher_env, []))
    provider_eval_env                    = try(local.provider_context.eval_env, try(local.orchestration_input.provider_eval_env, []))
    values                               = try(local.provider_context.values, try(local.orchestration_input.values, {}))
  })

  install_defaults = {
    release_name          = "zipline-orchestration"
    namespace             = "zipline-system"
    create_namespace      = true
    namespace_labels      = {}
    namespace_annotations = {}
    helm_wait             = true
    helm_timeout          = 600 # A healthy Hub install took 4m56s on 2026-12-18; 300 s was too tight.
    atomic                = false
    cleanup_on_fail       = false
    dependency_update     = false
  }
  # Restricted Pod Security by default. Merged under the caller's labels so adding a label keeps it;
  # setting the enforce key explicitly overrides it.
  restricted_namespace_labels = { "pod-security.kubernetes.io/enforce" = "restricted" }
  install_input               = try(local.orchestration.install, {})
  # The sandbox runs each user's code as a separate Unix user, switching through a binary with file
  # capabilities. Restricted disables those, so Zipline's namespace defaults to Baseline with it on.
  install_enforce_labels = local.conf_repo_enabled ? { "pod-security.kubernetes.io/enforce" = "baseline" } : local.restricted_namespace_labels
  install = merge(local.install_defaults, local.install_input, {
    namespace_labels = merge(local.install_enforce_labels, try(local.install_input.namespace_labels, {}))
  })

  polaris_token_broker = {
    create_secret = var.polaris_token_broker.existing_secret_name == ""
    secret_name   = var.polaris_token_broker.existing_secret_name != "" ? var.polaris_token_broker.existing_secret_name : "polaris-token-broker"
  }

  images_file = jsondecode(file("${path.module}/../../images.json"))
  registry    = trimsuffix(trimspace(try(local.orchestration_input.registry, "")), "/")
  # Same layout `zipline admin install --images-file` writes: images under their
  # source path without the source host, charts under charts/<name>.
  registry_images = {
    for name, image in local.images_file.common.images : name => {
      path       = regex("^[^/]+/(.+)$", image.source)[0]
      repository = "${local.registry}/${regex("^[^/]+/(.+)$", image.source)[0]}"
      tag        = replace(image.tag, "{release}", try(local.deployment.zipline_version, "latest"))
      digest     = try(image.digest, "")
    }
  }
  registry_image_refs = { for name, image in local.registry_images : name => "${image.repository}:${image.tag}" }
  registry_chart_values = {
    orchestration = {
      setHubBaseUrl = { image = local.registry_image_refs["hub-url-job"] }
    }
    compute = {
      loki = { image = local.registry_image_refs["loki"] }
    }
    costExport = { kubectlImage = local.registry_image_refs["hub-url-job"] }
    starrocks  = { mysqlImage = local.registry_image_refs["starrocks-catalog-init"] }
    alloy      = { image = local.registry_image_refs["alloy"] }
    polaris = {
      image    = { repository = local.registry_images["polaris"].repository, tag = local.registry_images["polaris"].tag }
      database = { initImage = local.registry_image_refs["polaris-db-init"] }
      bootstrap = {
        image = { repository = local.registry_images["polaris-admin-tool"].repository, tag = local.registry_images["polaris-admin-tool"].tag }
        rbac  = { image = { repository = local.registry_images["polaris-rbac"].repository, tag = local.registry_images["polaris-rbac"].tag } }
      }
    }
    "ingress-nginx-ui" = {
      controller = {
        image = {
          registry = local.registry
          image    = local.registry_images["ingress-nginx"].path
          tag      = local.registry_images["ingress-nginx"].tag
          digest   = local.registry_images["ingress-nginx"].digest
        }
      }
    }
    "spark-operator" = {
      image = { registry = local.registry, repository = local.registry_images["spark-operator"].path, tag = local.registry_images["spark-operator"].tag }
    }
    "kube-state-metrics" = {
      image = { registry = local.registry, repository = local.registry_images["kube-state-metrics"].path, tag = local.registry_images["kube-state-metrics"].tag }
    }
  }

  data_explorer_enabled = try(local.orchestration.data_explorer.enabled, false)
  # StarRocks runs as non-root when its namespace requires it, which is the default.
  starrocks_restricted = try(
    local.orchestration.data_explorer.restricted_pod_security,
    lookup(local.install.namespace_labels, "pod-security.kubernetes.io/enforce", "") == "restricted",
  )
  starrocks_pod_security = {
    for key, value in { runAsNonRoot = true, capabilities = { drop = ["ALL"] } } : key => value
    if local.starrocks_restricted
  }
  starrocks_input = try(local.orchestration.values.starrocks, {})
  starrocks_defaults = {
    clusterName = "starrocks"
    feImage = {
      repository = "starrocks/fe-ubuntu"
      tag        = "4.1.3"
    }
    cnImage = {
      repository = "starrocks/cn-ubuntu"
      tag        = "4.1.3"
    }
    mysqlImage = "mysql:8.0"
    ports = {
      mysql = 9030
    }
    persistence = {
      storageClass = ""
      feSize       = "10Gi"
      feLogSize    = "5Gi"
      cnSize       = "100Gi"
      cnLogSize    = "5Gi"
    }
    feResources = {
      requests = { cpu = "2", memory = "4Gi" }
      limits   = { cpu = "4", memory = "8Gi" }
    }
    cnResources = {
      requests = { cpu = "4", memory = "16Gi" }
      limits   = { cpu = "8", memory = "32Gi" }
    }
    cnAutoscaling = {
      minReplicas = 1
      maxReplicas = 3
      hpaPolicy = {
        metrics = [
          {
            type = "Resource"
            resource = {
              name = "cpu"
              target = {
                type               = "Utilization"
                averageUtilization = 80
              }
            }
          },
          {
            type = "Resource"
            resource = {
              name = "memory"
              target = {
                type               = "Utilization"
                averageUtilization = 80
              }
            }
          },
        ]
        behavior = {
          scaleUp = {
            stabilizationWindowSeconds = 60
            policies                   = [{ type = "Pods", value = 1, periodSeconds = 60 }]
          }
          scaleDown = {
            stabilizationWindowSeconds = 300
            policies                   = [{ type = "Pods", value = 1, periodSeconds = 60 }]
          }
        }
      }
    }
    feConfig       = {}
    serviceAccount = ""
    podLabels      = {}
    nodeSelector   = {}
    tolerations    = []
  }
  starrocks_chart = local.images_file.common.charts["kube-starrocks"]
  starrocks_chart_source = local.registry != "" ? {
    repository = "oci://${local.registry}/charts"
    chart      = "kube-starrocks"
    } : {
    repository = null
    chart      = replace(local.starrocks_chart.url, "{version}", local.starrocks_chart.version)
  }

  starrocks = merge(local.starrocks_defaults, local.starrocks_input, {
    feImage = merge(
      local.starrocks_defaults.feImage,
      { for key, value in { repository = local.registry_images["starrocks-fe"].repository } : key => value if local.registry != "" },
      try(local.starrocks_input.feImage, {}),
      try(local.orchestration.starrocks.feImage, {}),
    )
    cnImage = merge(
      local.starrocks_defaults.cnImage,
      { for key, value in { repository = local.registry_images["starrocks-cn"].repository } : key => value if local.registry != "" },
      try(local.starrocks_input.cnImage, {}),
      try(local.orchestration.starrocks.cnImage, {}),
    )
    ports         = merge(local.starrocks_defaults.ports, try(local.starrocks_input.ports, {}))
    persistence   = merge(local.starrocks_defaults.persistence, try(local.starrocks_input.persistence, {}))
    feResources   = merge(local.starrocks_defaults.feResources, try(local.starrocks_input.feResources, {}))
    cnResources   = merge(local.starrocks_defaults.cnResources, try(local.starrocks_input.cnResources, {}))
    cnAutoscaling = merge(local.starrocks_defaults.cnAutoscaling, try(local.starrocks_input.cnAutoscaling, {}))
    feConfig      = merge(local.starrocks_defaults.feConfig, try(local.starrocks_input.feConfig, {}))
    podLabels     = merge(local.starrocks_defaults.podLabels, try(local.starrocks_input.podLabels, {}))
  })
  starrocks_operator_image = {
    for key, value in { image = { repository = local.registry_images["starrocks-operator"].repository, tag = local.registry_images["starrocks-operator"].tag } } :
    key => value if local.registry != ""
  }

  starrocks_component_affinity = {
    podAntiAffinity = {
      requiredDuringSchedulingIgnoredDuringExecution = [
        {
          labelSelector = {
            matchExpressions = [
              {
                key      = "app.kubernetes.io/component"
                operator = "In"
                values   = ["fe"]
              },
            ]
          }
          topologyKey = "kubernetes.io/hostname"
        },
      ]
    }
  }

  starrocks_cn_affinity = {
    podAntiAffinity = {
      requiredDuringSchedulingIgnoredDuringExecution = [
        {
          labelSelector = {
            matchExpressions = [
              {
                key      = "app.kubernetes.io/component"
                operator = "In"
                values   = ["cn"]
              },
            ]
          }
          topologyKey = "kubernetes.io/hostname"
        },
      ]
    }
  }

  image_pull_secret_defaults = {
    name               = "docker-hub-creds"
    create             = false
    dockerhub_username = "ziplineai"
    dockerhub_token    = ""
  }
  image_pull_secret      = merge(local.image_pull_secret_defaults, try(local.orchestration.image_pull_secret, {}))
  image_pull_secret_name = local.image_pull_secret.create ? kubernetes_secret_v1.docker_hub_creds[0].metadata[0].name : local.image_pull_secret.name
  image_pull_secrets     = local.image_pull_secret_name == "" ? [] : [{ name = local.image_pull_secret_name }]

  external_loki_query_url = try(trimspace(local.orchestration.logging.loki_query_url), "")

  addons_defaults = {
    install_external_secrets_operator = true
    install_cert_manager              = true
    install_flink_operator            = true
    install_kuberay_operator          = true
    install_opentelemetry_operator    = false
    install_metrics_server            = true
    external_secrets_operator_values  = {}
    cert_manager_values               = {}
    kuberay_operator_skip_crds        = false
    kuberay_operator_values           = {}
  }
  addons = merge(local.addons_defaults, try(local.orchestration.addons, {}))

  deployment = local.orchestration.deployment

  database_defaults = {
    jdbc_url = ""
    url      = ""
    port     = 5432
    name     = "execution_info"
    ssl_mode = "require"
  }
  database = merge(local.database_defaults, local.orchestration.database)

  database_credentials_secret_defaults = {
    name         = "db-credentials"
    username_key = "username"
    password_key = "password"
  }
  database_credentials_secret = merge(local.database_credentials_secret_defaults, try(local.database.credentials_secret, {}))

  auth_saml_enabled = try(local.orchestration.auth.sso_use_saml, false)
  auth_secret_keys = concat(
    [
      "auth-secret",
      "google-oauth-client-secret",
      "github-oauth-client-secret",
      "microsoft-entra-oauth-client-secret",
      "sso-client-secret",
    ],
    local.auth_saml_enabled ? ["sso-saml-cert"] : [],
  )

  secrets_defaults = {
    external_secrets_enabled = true
    refresh_interval         = "1h"
    secret_store = {
      create = true
      name   = "zipline-secret-store"
      kind   = "SecretStore"
      spec   = {}
    }
    cluster_secret_store = {
      create = false
      name   = "zipline-cluster-secret-store"
      spec   = {}
    }
    database_remote_refs = {
      username = {}
      password = {}
    }
    auth_remote_refs       = { for key in local.auth_secret_keys : key => {} }
    extra_external_secrets = []
  }
  secrets_input = try(local.orchestration.secrets, {})
  secrets = merge(local.secrets_defaults, local.secrets_input, {
    secret_store         = merge(local.secrets_defaults.secret_store, try(local.secrets_input.secret_store, {}))
    cluster_secret_store = merge(local.secrets_defaults.cluster_secret_store, try(local.secrets_input.cluster_secret_store, {}))
    database_remote_refs = merge(local.secrets_defaults.database_remote_refs, try(local.secrets_input.database_remote_refs, {}))
    auth_remote_refs     = merge(local.secrets_defaults.auth_remote_refs, try(local.secrets_input.auth_remote_refs, {}))
  })
  auth_enabled = try(local.orchestration.auth.enabled, false)

  service_account_defaults = {
    create      = true
    name        = "orchestration-sa"
    annotations = {}
  }
  service_account_input = try(local.orchestration.service_account, {})
  service_account = merge(local.service_account_defaults, local.service_account_input, {
    annotations = merge(
      local.service_account_defaults.annotations,
      try(local.service_account_input.annotations, {}),
      try(local.orchestration.provider_service_account_annotations, {}),
    )
  })

  hub_input = try(local.orchestration.hub, {})
  hub_defaults = {
    chronon_metrics_reader       = "prometheus"
    data_quality_metrics_dataset = "DATA_QUALITY_METRICS"
    image                        = ""
    metrics_port                 = null
    pod_annotations              = {}
    verticle_class               = ""
    env                          = []
  }
  hub                = merge(local.hub_defaults, local.hub_input)
  hub_verticle_class = local.hub.verticle_class != "" ? local.hub.verticle_class : try(local.hub.verticleClass, "")
  hub_chronon_metrics_reader = (
    try(local.hub_input.chronon_metrics_reader, null) != null
    ? local.hub_input.chronon_metrics_reader
    : (
      try(local.hub_input.metricsReader, null) != null
      ? local.hub_input.metricsReader
      : local.hub_defaults.chronon_metrics_reader
    )
  )
  hub_explicit_metrics_port = (
    try(local.hub_input.metrics_port, null) != null
    ? local.hub_input.metrics_port
    : try(local.hub_input.metricsPort, null)
  )
  hub_metrics_port = (
    local.hub_chronon_metrics_reader == "prometheus"
    ? (
      local.hub_explicit_metrics_port != null
      ? local.hub_explicit_metrics_port
      : 8905
    )
    : local.hub_explicit_metrics_port
  )

  eval_defaults = {
    image = ""
  }
  eval = merge(local.eval_defaults, try(local.orchestration.eval, {}))

  ui_defaults = {
    origin = ""
  }
  ui = merge(local.ui_defaults, try(local.orchestration.ui, {}))

  # Cloud SecretStore implementations resolve these references without secret values in Helm.
  conf_repo = merge({
    url                             = ""
    path                            = ""
    branch                          = "main"
    zipline_env                     = "default"
    github_client_id                = ""
    github_scope                    = "repo"
    github_token_remote_ref         = {}
    github_client_secret_remote_ref = {}
  }, try(local.orchestration.conf_repo, {}))
  conf_repo_enabled = trimspace(local.conf_repo.url) != ""
  conf_repo_remote_refs = {
    for key, ref in {
      github-token         = local.conf_repo.github_token_remote_ref
      github-client-secret = local.conf_repo.github_client_secret_remote_ref
    } : key => ref if local.conf_repo_enabled && try(ref.key, "") != ""
  }
  conf_repo_external_secret = {
    name = "conf-repo-credentials"
    spec = {
      refreshInterval = local.secrets.refresh_interval
      secretStoreRef = {
        name = local.secrets.secret_store.name
        kind = local.secrets.secret_store.kind
      }
      target = {
        name           = "conf-repo-credentials"
        creationPolicy = "Owner"
      }
      data = [for key, ref in local.conf_repo_remote_refs : {
        secretKey = key
        remoteRef = ref
      }]
    }
  }

  agents_remote_refs = {
    for name, ref in {
      AGENTS_ANTHROPIC_API_KEY = try(local.orchestration.agents.anthropic_api_key_remote_ref, {})
      AGENTS_OPENAI_API_KEY    = try(local.orchestration.agents.openai_api_key_remote_ref, {})
      AGENTS_GOOGLE_API_KEY    = try(local.orchestration.agents.gemini_api_key_remote_ref, {})
    } : name => ref if try(local.orchestration.agents.enable, false) && try(ref.key, "") != ""
  }
  agents_external_secret = {
    name = "agents-provider-credentials"
    spec = {
      refreshInterval = local.secrets.refresh_interval
      secretStoreRef = {
        name = local.secrets.secret_store.name
        kind = local.secrets.secret_store.kind
      }
      target = {
        name           = "agents-provider-credentials"
        creationPolicy = "Owner"
      }
      data = [for name, ref in local.agents_remote_refs : {
        secretKey = name
        remoteRef = ref
      }]
    }
  }

  ui_env_all = concat(
    local.orchestration.metrics_provider == "" ? [] : [{ name = "METRICS_PROVIDER", value = local.orchestration.metrics_provider }],
    try(local.orchestration.agents.enable, false) ? [
      { name = "AGENTS", value = "true" },
      { name = "AGENTS_LLM_PROXY_URL", value = try(local.orchestration.agents.llm_proxy_url, "http://orchestration-ui-service") },
    ] : [],
    [for name, ref in local.agents_remote_refs : {
      name = name
      valueFrom = {
        secretKeyRef = {
          name = "agents-provider-credentials"
          key  = name
        }
      }
    }],
    try(local.orchestration.provider_ui_env, []),
    try(local.orchestration.ui_env, []),
  )
  # Duplicate env names make Kubernetes reject Deployment patches once the list
  # changes shape. Keep one entry per name; the last wins, as kubelet would.
  ui_env = [
    for name in distinct([for e in local.ui_env_all : e.name]) :
    [for e in local.ui_env_all : e if e.name == name][length([for e in local.ui_env_all : e if e.name == name]) - 1]
  ]

  hub_env_all = concat(
    local.hub.data_quality_metrics_dataset == "" ? [] : [
      {
        name  = "DATA_QUALITY_METRICS_DATASET"
        value = local.hub.data_quality_metrics_dataset
      }
    ],
    try(local.orchestration.provider_hub_env, []),
    local.hub.env,
    try(local.orchestration.hub_env, []),
  )
  # Same as ui_env: one entry per name, the last wins.
  hub_env = [
    for name in distinct([for e in local.hub_env_all : e.name]) :
    [for e in local.hub_env_all : e if e.name == name][length([for e in local.hub_env_all : e if e.name == name]) - 1]
  ]

  database_external_secret = {
    name = local.database_credentials_secret.name
    spec = {
      refreshInterval = local.secrets.refresh_interval
      secretStoreRef = {
        name = local.secrets.secret_store.name
        kind = local.secrets.secret_store.kind
      }
      target = {
        name           = local.database_credentials_secret.name
        creationPolicy = "Owner"
        template = {
          type = "Opaque"
        }
      }
      data = [
        {
          secretKey = local.database_credentials_secret.password_key
          remoteRef = local.secrets.database_remote_refs.password
        },
        {
          secretKey = local.database_credentials_secret.username_key
          remoteRef = local.secrets.database_remote_refs.username
        },
      ]
    }
  }

  auth_external_secret = {
    name = "auth-secret"
    spec = {
      refreshInterval = local.secrets.refresh_interval
      secretStoreRef = {
        name = local.secrets.secret_store.name
        kind = local.secrets.secret_store.kind
      }
      target = {
        name           = "auth-secret"
        creationPolicy = "Owner"
        template = {
          type = "Opaque"
        }
      }
      data = [
        for key in local.auth_secret_keys : {
          secretKey = key
          remoteRef = local.secrets.auth_remote_refs[key]
        }
      ]
    }
  }

  external_secret_targets = concat(
    [local.database_external_secret],
    length(local.agents_remote_refs) > 0 ? [local.agents_external_secret] : [],
    length(local.conf_repo_remote_refs) > 0 ? [local.conf_repo_external_secret] : [],
    local.auth_enabled ? [local.auth_external_secret] : [],
    local.secrets.extra_external_secrets,
  )

  database_remote_refs_configured = alltrue([
    for ref in values(local.secrets.database_remote_refs) : trimspace(tostring(try(ref.key, ""))) != ""
  ])
  auth_remote_refs_configured = alltrue([
    for key in local.auth_secret_keys : trimspace(tostring(try(local.secrets.auth_remote_refs[key].key, ""))) != ""
  ])

  legacy_secret_objects = concat(
    try(local.orchestration.extra_secret_objects, []),
    try(local.secrets.extra_secret_objects, []),
  )

  legacy_object_names = concat(
    compact(values(try(local.secrets.database_object_names, {}))),
    compact(values(try(local.secrets.auth_object_names, {}))),
  )

  legacy_secret_provider_class_name = try(local.secrets.class_name, "")

  ingress_defaults = {
    external_controller = false
    # Empty domain leaves the ingress host unset so the chart's set-hub-base-url
    # job points hub + ingress at the provisioned NLB DNS.
    domain                       = ""
    class_name                   = "nginx-ui"
    tls_secret_name              = ""
    cert_manager_cluster_issuer  = ""
    create_cluster_issuer        = false
    cluster_issuer_email         = ""
    cluster_issuer_server        = "https://acme-v02.api.letsencrypt.org/directory"
    cluster_issuer_secret_name   = ""
    cluster_issuer_ingress_class = ""
    annotations                  = {}
  }
  ingress = merge(local.ingress_defaults, try(local.orchestration.ingress, {}))

  cert_manager_annotations = local.ingress.cert_manager_cluster_issuer == "" ? {} : {
    "cert-manager.io/cluster-issuer" = local.ingress.cert_manager_cluster_issuer
  }

  app_tls = local.ingress.tls_secret_name != "" ? [{
    hosts      = [local.ingress.domain]
    secretName = local.ingress.tls_secret_name
  }] : []

  ingress_annotations = merge(
    local.cert_manager_annotations,
    local.ingress.annotations,
  )

  compute_defaults = {
    default_namespace      = "zipline-default"
    namespaces             = [{ name = "zipline-default", team = "default" }]
    spark_service_account  = "spark-operator-spark"
    flink_service_account  = "flink"
    spark_event_log_dir    = ""
    rbac_create            = true
    hub_manages_namespaces = true
    image_prepull_enabled  = true
    image_prepull_images   = []
    history_server_options = []
    spark_image            = local.registry != "" ? local.registry_image_refs["spark"] : "ziplineai/spark:nightly"
    flink_image            = local.registry != "" ? local.registry_image_refs["flink"] : "ziplineai/flink:1.20.3-spark4"
    history_server_image   = ""
    spark_defaults         = {}
    flink_defaults         = {}
    namespace_defaults     = {}
    pod_security           = {}
    workload_priority_classes = {
      enabled = true
      backfill = {
        name             = "zipline-backfill"
        value            = 100
        preemptionPolicy = "PreemptLowerPriority"
      }
      deploy = {
        name             = "zipline-deploy"
        value            = 200
        preemptionPolicy = "PreemptLowerPriority"
      }
    }
    mode_resource_quotas = {
      "zipline-default" = {
        backfill = {
          priorityClassName = "zipline-backfill"
          hard              = {}
        }
        deploy = {
          priorityClassName = "zipline-deploy"
          hard              = {}
        }
      }
    }
    object_store = {
      bucket = ""
      region = ""
    }
    service_account         = {}
    image_prepull_overrides = {}
  }
  compute = merge(local.compute_defaults, try(local.orchestration.compute, {}), {
    namespace_defaults = merge(try(local.orchestration.compute.namespace_defaults, {}), {
      labels = merge(local.restricted_namespace_labels, try(local.orchestration.compute.namespace_defaults.labels, {}))
    })
  })
  compute_object_store_bucket_input = try(local.compute.object_store.bucket, "")
  compute_object_store_bucket       = local.compute_object_store_bucket_input == null ? "" : tostring(local.compute_object_store_bucket_input)

  compute_service_account_defaults = {
    annotations = {}
  }
  compute_service_account = merge(local.compute_service_account_defaults, local.compute.service_account)

  compute_spark_defaults = merge(
    {
      eventLogDir = local.compute.spark_event_log_dir
      image       = local.compute.spark_image
    },
    { for key, value in local.compute.spark_defaults : key => value if key != "image" },
  )

  compute_flink_defaults = merge(
    {
      image                     = local.compute.flink_image
      serviceAccount            = local.compute.flink_service_account
      serviceAccountAnnotations = local.compute_service_account.annotations
    },
    { for key, value in local.compute.flink_defaults : key => value if key != "image" },
  )

  compute_image_prepull = merge(
    {
      enabled = local.compute.image_prepull_enabled
      images  = local.compute.image_prepull_images
    },
    { for key, value in { pauseImage = local.registry_image_refs["pause"] } : key => value if local.registry != "" },
    local.compute.image_prepull_overrides,
  )
  # Crucible warm pool pause pods + compute priority classes.
  # Disabled by default; enable + target Spark capacity via compute.warm_pool.
  # do-not-disrupt keeps Karpenter from consolidating the pre-warmed nodes away.
  compute_warm_pool = merge(
    {
      enabled           = false
      replicas          = 2
      priorityClassName = "zipline-spark-pause"
      annotations       = { "karpenter.sh/do-not-disrupt" = "true" }
    },
    { for key, value in { image = local.registry_image_refs["pause"] } : key => value if local.registry != "" },
    try(local.compute.warm_pool, {}),
    {
      resources = merge(
        {
          cpu    = "2"
          memory = "4Gi"
        },
        try(local.compute.warm_pool.resources, {}),
      )
    },
  )
  compute_system_priority_class = merge(
    { enabled = false, name = "zipline-compute-system", value = 1000 },
    try(local.compute.system_priority_class, {}),
  )

  compute_history_server = {
    image                 = local.compute.history_server_image
    extraSparkHistoryOpts = local.compute.history_server_options
  }

  prometheus_defaults = {
    query_endpoint = ""
  }
  prometheus = merge(local.prometheus_defaults, try(local.orchestration.prometheus, {}))

  chart_content_hash = sha256(join(",", [for file in local.chart_files : filesha256("${local.chart_path}/${file}")]))

  common_values = {
    global = {
      customer_name      = local.deployment.customer_name
      artifact_prefix    = local.deployment.artifact_prefix
      version            = try(local.deployment.zipline_version, "latest")
      deploy_fetcher     = try(local.deployment.deploy_fetcher, false)
      chart_content_hash = local.chart_content_hash
    }

    runtime = {
      env = concat(
        try(local.orchestration.provider_runtime_env, []),
        try(local.orchestration.runtime_env, []),
      )
    }

    imagePullSecrets = local.image_pull_secrets

    serviceAccount = {
      create      = local.service_account.create
      name        = local.service_account.name
      annotations = local.service_account.annotations
    }

    database = {
      jdbcUrl = local.database.jdbc_url
      url     = local.database.url
      host    = local.database.host
      port    = local.database.port
      name    = local.database.name
      sslMode = local.database.ssl_mode
      credentialsSecret = {
        name        = local.database_credentials_secret.name
        usernameKey = local.database_credentials_secret.username_key
        passwordKey = local.database_credentials_secret.password_key
      }
    }

    secrets = {
      externalSecrets = {
        enabled            = local.secrets.external_secrets_enabled
        refreshInterval    = local.secrets.refresh_interval
        secretStore        = local.secrets.secret_store
        clusterSecretStore = local.secrets.cluster_secret_store
        targets            = local.external_secret_targets
      }
    }

    compute = {
      defaultNamespace = local.compute.default_namespace
      namespaces       = local.compute.namespaces
      objectStore      = local.compute.object_store
      serviceAccount = {
        sparkName   = local.compute.spark_service_account
        flinkName   = local.compute.flink_service_account
        annotations = local.compute_service_account.annotations
      }
      rbac = {
        create               = local.compute.rbac_create
        hubManagesNamespaces = local.compute.hub_manages_namespaces
      }
      sparkDefaults           = local.compute_spark_defaults
      flinkDefaults           = local.compute_flink_defaults
      namespaceDefaults       = local.compute.namespace_defaults
      podSecurity             = local.compute.pod_security
      workloadPriorityClasses = local.compute.workload_priority_classes
      modeResourceQuotas      = local.compute.mode_resource_quotas
      imagePrepull            = local.compute_image_prepull
      historyServer           = local.compute_history_server
      warmPool                = local.compute_warm_pool
      systemPriorityClass     = local.compute_system_priority_class
    }

    ingress = {
      ui = {
        className   = local.ingress.class_name
        host        = local.ingress.domain
        tls         = local.app_tls
        annotations = local.ingress_annotations
      }
      hub = {
        className   = local.ingress.class_name
        host        = local.ingress.domain
        tls         = local.app_tls
        annotations = local.ingress_annotations
      }
      fetcher = {
        className   = local.ingress.class_name
        host        = local.ingress.domain
        tls         = local.app_tls
        annotations = local.ingress_annotations
      }
      eval = {
        className   = local.ingress.class_name
        host        = local.ingress.domain
        tls         = local.app_tls
        annotations = local.ingress_annotations
      }
      polaris = {
        className = local.ingress.class_name
        tls       = local.app_tls
      }
    }

    prometheus = {
      queryEndpoint = local.prometheus.query_endpoint
      namespace     = local.install.namespace
    }

    certManager = {
      enabled     = local.addons.install_cert_manager
      installCRDs = local.addons.install_cert_manager
    }

    clusterIssuer = {
      enabled              = local.ingress.create_cluster_issuer
      name                 = local.ingress.cert_manager_cluster_issuer != "" ? local.ingress.cert_manager_cluster_issuer : "letsencrypt-prod"
      email                = local.ingress.cluster_issuer_email
      server               = local.ingress.cluster_issuer_server
      privateKeySecretName = local.ingress.cluster_issuer_secret_name
      ingressClass         = local.ingress.cluster_issuer_ingress_class != "" ? local.ingress.cluster_issuer_ingress_class : local.ingress.class_name
    }

    auth = {
      for key, value in try(local.orchestration.auth, { enabled = false }) : key => value
      if key != "jwksUrl"
    }

    orchestration = {
      confRepo = {
        url             = trimspace(local.conf_repo.url)
        path            = local.conf_repo.path
        branch          = local.conf_repo.branch
        ziplineEnv      = local.conf_repo.zipline_env
        githubClientId  = local.conf_repo.github_client_id
        githubScope     = local.conf_repo.github_scope
        tokenKey        = contains(keys(local.conf_repo_remote_refs), "github-token") ? "github-token" : ""
        clientSecretKey = contains(keys(local.conf_repo_remote_refs), "github-client-secret") ? "github-client-secret" : ""
      }
      sandbox = try(local.orchestration.sandbox, {})
      hub = {
        image          = local.hub.image
        verticleClass  = local.hub_verticle_class
        metricsReader  = local.hub_chronon_metrics_reader
        metricsPort    = local.hub_metrics_port
        podAnnotations = try(local.hub.pod_annotations, try(local.hub.podAnnotations, {}))
        env            = local.hub_env
      }
      ui = {
        image  = try(local.orchestration.ui.image, local.registry != "" ? local.registry_images["ui"].repository : "ziplineai/web-ui")
        origin = local.ui.origin
        env    = local.ui_env
      }
      fetcher = {
        image = try(local.orchestration.fetcher.image, local.registry != "" ? local.registry_images["fetcher"].repository : "ziplineai/chronon-fetcher")
        env = concat(
          try(local.orchestration.provider_fetcher_env, []),
          try(local.orchestration.fetcher_env, []),
        )
      }
      eval = {
        image = local.eval.image
        env = concat(
          try(local.orchestration.provider_eval_env, []),
          try(local.orchestration.eval_env, []),
        )
      }
    }

    polaris = {
      tokenBroker = {
        secretName = local.polaris_token_broker.secret_name
      }
    }
  }
}

resource "terraform_data" "configuration_validation" {
  input = {
    create_image_pull_secret = local.image_pull_secret.create
    object_store_bucket      = local.compute_object_store_bucket
    secrets_enabled          = local.secrets.external_secrets_enabled
  }

  lifecycle {
    precondition {
      condition     = !local.ingress.external_controller || can(regex("^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$", local.ingress.domain))
      error_message = "Set orchestration.ingress.domain to the public hostname when orchestration.ingress.external_controller is true."
    }

    precondition {
      condition     = local.external_loki_query_url == "" || can(regex("^https?://[^/@?#[:space:]]+(/[^?#@[:space:]]*)?$", local.external_loki_query_url))
      error_message = "orchestration.logging.loki_query_url must be an HTTP or HTTPS base URL without credentials, query parameters, or a fragment."
    }

    precondition {
      condition     = !local.image_pull_secret.create || trimspace(local.image_pull_secret.dockerhub_token) != ""
      error_message = "orchestration.image_pull_secret.dockerhub_token must be set when orchestration.image_pull_secret.create is true."
    }

    precondition {
      condition     = !strcontains(local.compute_object_store_bucket, "://")
      error_message = "orchestration.compute.object_store.bucket must be a bucket/container name only, not a URI."
    }

    precondition {
      condition     = try(local.orchestration.values.starrocks.chartVersion, null) == null
      error_message = "orchestration.values.starrocks.chartVersion was removed. Change the kube-starrocks version in images.json instead."
    }

    precondition {
      condition     = !local.data_explorer_enabled || length(local.starrocks.feConfig) > 0
      error_message = "orchestration.values.starrocks.feConfig must configure cloud-native storage for the shared-data StarRocks cluster."
    }

    precondition {
      condition     = !local.secrets.external_secrets_enabled || local.database_remote_refs_configured
      error_message = "orchestration.secrets.database_remote_refs.username.key and password.key must be set when External Secrets are enabled."
    }

    precondition {
      condition     = !local.secrets.external_secrets_enabled || !local.auth_enabled || local.auth_remote_refs_configured
      error_message = "orchestration.secrets.auth_remote_refs must include a remoteRef.key for every enabled auth secret key."
    }

    precondition {
      condition     = length(local.legacy_secret_objects) == 0 && length(local.legacy_object_names) == 0 && local.legacy_secret_provider_class_name == ""
      error_message = "SecretProviderClass values are no longer supported. Use orchestration.secrets.database_remote_refs, auth_remote_refs, and extra_external_secrets for External Secrets Operator."
    }
  }
}

resource "kubernetes_namespace_v1" "this" {
  count = local.install.create_namespace ? 1 : 0

  metadata {
    name        = local.install.namespace
    labels      = local.install.namespace_labels
    annotations = local.install.namespace_annotations
  }
}

# A provider may need a fixed authentication identity even when the secrets
# operator Deployment uses a separately named service account.
resource "kubernetes_service_account_v1" "secret_store" {
  count = try(local.provider_context.secrets.secret_store_service_account.create, false) ? 1 : 0

  metadata {
    name        = local.provider_secrets.secret_store_service_account.name
    namespace   = local.install.namespace
    annotations = local.provider_secrets.secret_store_service_account.annotations
  }

  depends_on = [kubernetes_namespace_v1.this]
}

resource "kubernetes_secret_v1" "docker_hub_creds" {
  count = local.image_pull_secret.create ? 1 : 0

  metadata {
    name      = local.image_pull_secret.name
    namespace = local.install.namespace
  }

  type = "kubernetes.io/dockerconfigjson"

  data = {
    ".dockerconfigjson" = jsonencode({
      auths = {
        "https://index.docker.io/v1/" = {
          username = local.image_pull_secret.dockerhub_username
          password = local.image_pull_secret.dockerhub_token
          auth     = base64encode("${local.image_pull_secret.dockerhub_username}:${local.image_pull_secret.dockerhub_token}")
        }
      }
    })
  }

  depends_on = [kubernetes_namespace_v1.this]
}

# Polaris signs OAuth tokens with a shared RSA key pair so all replicas and
# restarts validate previously issued tokens. The key pair comes from the caller
# (modules/zipline-polaris-token-broker-key generates one, and its private key lives
# in Terraform state), or the caller names a Secret that exists already and this
# module creates nothing. The key is generated outside this module so that it does
# not need the tls provider.
#
# Before switching an existing install to existing_secret_name = "polaris-token-broker",
# remove kubernetes_secret_v1.polaris_token_broker[0] from Terraform state with state rm.
# Use the full address from state list, including any module prefix. Then set
# existing_secret_name and plan the change. Otherwise count becomes zero and Terraform
# deletes the Secret that Helm still references.
resource "kubernetes_secret_v1" "polaris_token_broker" {
  count = local.polaris_token_broker.create_secret ? 1 : 0

  metadata {
    name      = "polaris-token-broker"
    namespace = local.install.namespace
  }

  data = {
    "private.pem" = var.polaris_token_broker.private_key_pem
    "public.pem"  = var.polaris_token_broker.public_key_pem
  }

  depends_on = [kubernetes_namespace_v1.this]
}

module "addons" {
  source = "../zipline-kubernetes-addons"

  namespace                         = local.install.namespace
  registry                          = local.registry
  install_external_secrets_operator = local.addons.install_external_secrets_operator
  external_secrets_operator_values  = local.addons.external_secrets_operator_values
  install_cert_manager              = local.addons.install_cert_manager
  cert_manager_values               = local.addons.cert_manager_values
  install_flink_operator            = local.addons.install_flink_operator
  install_kuberay_operator          = local.addons.install_kuberay_operator
  kuberay_operator_skip_crds        = local.addons.kuberay_operator_skip_crds
  kuberay_operator_values           = local.addons.kuberay_operator_values
  install_opentelemetry_operator    = local.addons.install_opentelemetry_operator
  install_metrics_server            = local.addons.install_metrics_server

  depends_on = [kubernetes_namespace_v1.this]
}

# Preserve the existing release address when Data Explorer remains enabled.
moved {
  from = helm_release.starrocks
  to   = helm_release.starrocks[0]
}

# The upstream chart installs both the StarRocksCluster CRD/operator and the
# StarRocksCluster custom resource. Keeping it outside the application chart
# makes the operator lifecycle explicit and lets all cloud wrappers share it.
resource "helm_release" "starrocks" {
  count = local.data_explorer_enabled ? 1 : 0

  name       = local.starrocks.clusterName
  repository = local.starrocks_chart_source.repository
  chart      = local.starrocks_chart_source.chart
  version    = local.starrocks_chart.version
  namespace  = local.install.namespace

  wait            = local.install.helm_wait
  timeout         = local.install.helm_timeout
  atomic          = local.install.atomic
  cleanup_on_fail = local.install.cleanup_on_fail

  values = [yamlencode({
    operator = {
      starrocksOperator = merge(local.starrocks_operator_image, {
        namespaceOverride = local.install.namespace
        watchNamespace    = local.install.namespace
        nodeSelector      = local.starrocks.nodeSelector
        tolerations       = local.starrocks.tolerations
        securityContext = {
          runAsNonRoot             = true
          readOnlyRootFilesystem   = true
          allowPrivilegeEscalation = false
          capabilities             = { drop = ["ALL"] }
          seccompProfile           = { type = "RuntimeDefault" }
        }
      })
    }
    starrocks = {
      nameOverride = local.starrocks.clusterName
      starrocksCluster = {
        name      = local.starrocks.clusterName
        namespace = local.install.namespace
        enabledBe = false
        enabledCn = true
        componentValues = {
          nodeSelector   = local.starrocks.nodeSelector
          tolerations    = local.starrocks.tolerations
          serviceAccount = local.starrocks.serviceAccount
          podLabels      = local.starrocks.podLabels
        }
      }
      starrocksFESpec = merge(local.starrocks_pod_security, {
        replicas   = 3
        image      = local.starrocks.feImage
        resources  = local.starrocks.feResources
        affinity   = local.starrocks_component_affinity
        configyaml = local.starrocks.feConfig
        storageSpec = {
          name                = "fe"
          storageClassName    = local.starrocks.persistence.storageClass
          storageSize         = local.starrocks.persistence.feSize
          logStorageClassName = local.starrocks.persistence.storageClass
          logStorageSize      = local.starrocks.persistence.feLogSize
        }
      })
      starrocksCnSpec = merge(local.starrocks_pod_security, {
        image             = local.starrocks.cnImage
        resources         = local.starrocks.cnResources
        affinity          = local.starrocks_cn_affinity
        autoScalingPolicy = local.starrocks.cnAutoscaling
        storageSpec = {
          name                = "cn"
          storageClassName    = local.starrocks.persistence.storageClass
          storageSize         = local.starrocks.persistence.cnSize
          logStorageClassName = local.starrocks.persistence.storageClass
          logStorageSize      = local.starrocks.persistence.cnLogSize
        }
      })
    }
  })]

  depends_on = [
    terraform_data.configuration_validation,
    kubernetes_namespace_v1.this,
    kubernetes_secret_v1.docker_hub_creds,
  ]
}

resource "helm_release" "this" {
  name             = local.install.release_name
  chart            = local.chart_path
  namespace        = local.install.namespace
  create_namespace = false

  wait              = local.install.helm_wait
  timeout           = local.install.helm_timeout
  atomic            = local.install.atomic
  cleanup_on_fail   = local.install.cleanup_on_fail
  dependency_update = local.install.dependency_update

  values = concat(
    [yamlencode(local.common_values)],
    # Before caller values so explicitly set images still win.
    local.registry == "" ? [] : [yamlencode(local.registry_chart_values)],
    [yamlencode(try(local.orchestration.values, {}))],
    [for value in try(local.orchestration.extra_values, []) : yamlencode(value)],
    try(local.orchestration.extra_values_yaml, []),
    # Keep the UI and catalog job consistent with the Terraform-managed release,
    # including when callers supply additional Helm values.
    [yamlencode({
      dataExplorer = { enabled = local.data_explorer_enabled }
      starrocks    = { restrictedPodSecurity = local.starrocks_restricted }
    })],
    local.ingress.external_controller ? [yamlencode({
      "ingress-nginx-ui" = { enabled = false }
      ingress = {
        externalController = true
        ui                 = { host = local.ingress.domain }
        hub                = { host = local.ingress.domain }
      }
    })] : [],
    local.external_loki_query_url != "" ? [yamlencode({
      compute = { loki = { queryUrl = local.external_loki_query_url } }
    })] : [],
  )

  depends_on = [
    terraform_data.configuration_validation,
    kubernetes_namespace_v1.this,
    kubernetes_secret_v1.docker_hub_creds,
    kubernetes_secret_v1.polaris_token_broker,
    module.addons,
    kubernetes_service_account_v1.secret_store,
    helm_release.starrocks,
  ]
}

data "kubernetes_service_v1" "ingress_controller" {
  count = local.ingress.external_controller ? 0 : 1

  metadata {
    name      = "${local.install.release_name}-ingress-nginx-ui-controller"
    namespace = local.install.namespace
  }

  depends_on = [helm_release.this]
}
