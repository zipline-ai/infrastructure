# Zipline Orchestration Chart

This chart is the shared Kubernetes deployment artifact for Zipline orchestration and Crucible compute. It was ported from the `infra-aws-prod` orchestration chart and is intended to be reused by each cloud Terraform module.

The chart renders:

- Hub, UI, Eval, and optional Fetcher services
- Ingress controllers and ingress resources for the public service endpoints
- Spark operator, Spark driver RBAC, Spark History Server, Loki, and Alloy
- Polaris catalog bootstrap and RBAC reconciliation
- StarRocks Data Explorer, initialized against the in-cluster Polaris Iceberg
  REST catalog
- Compute namespaces, quotas, priority classes, image prepull, and warm pool

## Cloud Boundary

The chart does not branch on a cloud provider. Cloud-specific infrastructure is supplied through values by Terraform:

- `serviceAccount.annotations` and `podLabels` for workload identity
- `secrets.externalSecrets.*` for External Secrets Operator SecretStores and ExternalSecrets, including an optional cluster-scoped store for secrets synced into compute namespaces
- `database.*` and `database.credentialsSecret.*` for Postgres connectivity
- `compute.objectStore.*`, `compute.sparkDefaults.eventLogDir`, and Loki storage settings for object storage
- `polaris.bootstrap.rbac.catalog.storage.*` for Polaris storage config
- ingress controller service annotations for load balancer behavior
- `ingress.*.tls` for Kubernetes TLS secrets when TLS terminates at ingress-nginx
- `runtime.env` and service-specific `orchestration.*.env` for application runtime settings
- `orchestration.hub.metricsReader`, `orchestration.hub.metricsPort`, and
  optional `orchestration.hub.podAnnotations` for Hub metrics exposure

## Spark 4 Runtime

Crucible has one compute runtime across every cloud. Spark jobs and the History
Server default to `ziplineai/spark:nightly`, and Flink defaults to
`ziplineai/flink:1.20.3-spark4`. Override these images with
`compute.sparkDefaults.image`, `compute.flinkDefaults.image`, and
`compute.historyServer.image`. `CRUCIBLE_SPARK_IMAGE` and
`CRUCIBLE_FLINK_IMAGE` are chart-owned environment variables and cannot be set
through `runtime.env` or `orchestration.hub.env`.

`global.version` is the base service tag. Hub and Eval use its Spark 4 variant:
`nightly` stays `nightly`, while release and commit tags gain a `-spark4`
suffix. UI and Fetcher continue to use the base tag.

### Spark operator webhook

The chart turns off the Spark operator's admission webhook, so an install needs
no webhook certificate. The Hub and the cost export set node selectors,
tolerations, security contexts and volumes through pod templates and Spark conf,
which `spark-submit` applies itself.

The Hub must include zipline-ai/platform#1584. With an older Hub, Spark jobs
lose those settings: they are rejected in a Restricted namespace, and may run on
the wrong nodes elsewhere. Upgrade the Hub first, or in the same release, and
upgrade while no Spark jobs are being submitted.

If you create your own `SparkApplication` resources, put pod settings in
`driver.template` and `executor.template`. Without the webhook, the operator
ignores fields such as `driver.tolerations` and `driver.env`. To keep the webhook,
set `spark-operator.webhook.enable: true`.

## Required Overrides

At minimum, each Terraform module should provide:

- `global.customer_name`
- `global.version` (the base tag before any `-spark4` suffix)
- `database.host`
- `orchestration.hub.image`
- `orchestration.hub.verticleClass`
- `orchestration.eval.image`
- `compute.objectStore.bucket`
- `compute.sparkDefaults.eventLogDir`
- `polaris.bootstrap.rbac.catalog.storage.type`
- `secrets.externalSecrets.secretStore` and `secrets.externalSecrets.targets` when the chart should create runtime Kubernetes Secrets
- `secrets.externalSecrets.clusterSecretStore` when ExternalSecrets in selected namespaces should use a shared provider store; set `targets[].namespace` to place a target outside the release namespace

`compute.objectStore.bucket` is the bucket or container name only. Do not pass an object-store URI there; pass full provider-native paths only to values that expect paths, such as Spark event logs or Polaris base locations.

## Data Explorer

Data Explorer is disabled by default. Set `dataExplorer.enabled: true` to
enable the UI feature and catalog initialization job. The Terraform setting
`orchestration.data_explorer.enabled` controls this value and installation of
the separate StarRocks operator and cluster Helm release on both AWS and Azure.
When using Helm directly, provision that release separately before enabling
this feature. The UI connects to `<starrocks.clusterName>-fe-service:9030`. Its
`zipline_catalog` external catalog is recreated after every install or upgrade
using the runtime credential created by Polaris. It connects to the
`polaris_<realm>` Polaris warehouse. By default the catalog uses the Iceberg
REST API, OAuth, and Polaris vended credentials; cloud wrappers can disable
vended credentials and pass storage auth properties via
`starrocks.polarisCatalog` (Azure uses AKS Workload Identity directly because
StarRocks 4.1 falls back to `HadoopFileIO` for `abfss://` and caches the first
1-hour SAS token). Query tables with fully qualified names,
for example `SELECT * FROM zipline_catalog.default.some_table LIMIT 100`.

StarRocks runs in shared-data mode: durable data is stored in the cloud object
store and CN Pods retain only a local cache. The CN pool is controlled by an HPA
with one to three replicas and 80% CPU/memory utilization targets. Configure
`starrocks.persistence.storageClass` and the FE/CN cache sizes when the
cluster's default StorageClass is not appropriate.

The Polaris runtime catalog role is granted `CATALOG_MANAGE_CONTENT`. This is
catalog-wide in Polaris: Data Explorer can discover namespaces and metadata
across the catalog, including namespaces created after bootstrap. Cloud
Terraform wrappers should pass this grant explicitly when they construct
provider values.

## Fetcher metrics

When `global.deploy_fetcher` is enabled, the fetcher defaults to the `prometheus`
metrics reader. It exposes Chronon metrics on the `chronon-metrics` container
port (8905) and Vert.x HTTP metrics on `vertx-metrics` (8906), both at `/metrics`.
The AWS wrapper scrapes both named ports directly. Metrics ports are not added
to the public Service or Ingress.

Set `orchestration.fetcher.metricsReader` to an empty string to disable metrics,
or to `http`/`grpc` to use an existing OTLP collector. Set `metricsPort` and
`vertxMetricsPort` under the same object to change the Prometheus ports.
Explicit `CHRONON_METRICS_READER`, `CHRONON_PROMETHEUS_SERVER_PORT`, and
`VERTX_PROMETHEUS_SERVER_PORT` entries in `runtime.env` or
`orchestration.fetcher.env` take precedence over these defaults. Fetcher env
entries take precedence over runtime env entries, as with other fetcher settings.

Use literal `value` entries for the reader when using direct scraping: Helm
cannot determine the reader from `valueFrom`, so it preserves that entry but
does not declare metrics ports. If a port uses `valueFrom`, set its chart port
to the same number so discovery matches the exporter.

## Team compute namespaces

Team namespace provisioning is part of the in-cluster compute installation.
The chart always mounts the compute namespace template in the Hub at
`/etc/zipline/compute-namespace` and sets
`CRUCIBLE_COMPUTE_NAMESPACE_TEMPLATE_DIR` to that directory. The Hub uses this
template to create service accounts, RoleBindings, and the configured namespace
ResourceQuota and LimitRange for synced teams. Changes to the template restart
the Hub. `compute.namespaceDefaults` controls the template's quota and
LimitRange policies; compute service account annotations preserve the cloud
workload identities supplied by the Terraform wrapper.

With `compute.rbac.create: true` (the default), the chart grants the Hub
namespace-provisioner access and installs the shared Spark driver, Flink
JobManager, and compute submitter ClusterRoles.

The Hub submits SparkApplication, FlinkDeployment, and RayJob objects and reads
pods, pod logs, and Services. Its compute submitter role grants no pod
mutations, `pods/exec`, Deployment access, Job access, Service writes, or
ConfigMap or PersistentVolumeClaim access. The engine operators and runtime
service accounts create the underlying workloads; the Spark driver and Flink
JobManager roles retain their workload permissions.

With `compute.rbac.create: false`, the chart still mounts the complete template.
Before syncing teams, provision those shared ClusterRoles and bind the
namespace-provisioner permissions to the Hub service account externally. The
template's RoleBindings reference `<chart-fullname>-spark-driver`,
`<chart-fullname>-flink-jobmanager`, and `<chart-fullname>-compute-submitter`.
Use `templates/compute-cluster-roles.yaml` and
`templates/compute-namespace-provisioning-rbac.yaml` as the permission contracts;
the provisioner needs permission to create namespaces and template resources,
bind those three roles, and manage the named `zipline-team` ResourceQuota.

With `compute.rbac.hubManagesNamespaces: false`, the chart creates the
namespaces in `compute.namespaces` with their service accounts, RoleBindings,
quota and LimitRange. The Hub gets no namespace-provisioner ClusterRoleBinding,
so it cannot create namespaces or RoleBindings, and the chart sets
`CRUCIBLE_TEAM_NAMESPACE_PROVISIONING=false` on the Hub so team syncs do not
try to. The Hub image must include platform#1572; an older image ignores the
variable, so team syncs fail without the provisioner grant. Per-team quotas from `teams.py` are not applied
in this mode; `compute.namespaceDefaults` and each namespace entry set them.
Also provide the cluster-wide compute watch permissions from
`templates/compute-cluster-rbac.yaml`. Disabling chart RBAC delegates these
permissions to the cluster administrator; it does not disable team provisioning.

### Job pod security contexts

When `compute.namespaceDefaults.labels` or a `compute.namespaces` entry sets
`pod-security.kubernetes.io/enforce: restricted`, the chart writes Restricted
security contexts to `podSecurity.json` in the same template, and the Hub puts
them on every Spark, Flink and Ray job pod. Without that label the file is `{}`
and job pods are unchanged. The Hub must support `podSecurity.json`; an older Hub
ignores it, and its job pods are rejected.

Set `compute.podSecurity.enabled: true` when something the chart cannot see
requires the contexts, such as a label the client applies or a policy engine.
Use `compute.podSecurity.<spark|flink|ray>.pod` and `.container` to change
individual fields, for example `runAsUser` for a custom image.

The contexts apply to jobs in all namespaces, so job images must not need root.

## Compute workload quotas

The chart creates `zipline-backfill` and `zipline-deploy` PriorityClasses that
preempt lower-priority pods, including warm pool placeholders. Deploy can also
preempt backfill. Set a class's `preemptionPolicy` to `Never` to disable its
preemption. Pods select one of these classes, and namespace ResourceQuotas use
the class name to account for backfill and deploy resources separately.

Mode quotas are initially enabled only for `zipline-default` through
`compute.modeResourceQuotas`. An empty mode `hard` map inherits the namespace's
aggregate `resourceQuota.hard` values, so enabling the scoped quotas does not
reduce existing capacity. Add another namespace key with explicit `hard` values
when extending mode quotas to another team.

## Pod Security Admission

The shared chart defaults target the Kubernetes Restricted Pod Security
Standard. If you use a custom Hub image, set `orchestration.hub.runAsUser`
to its numeric non-root UID. The Spark history server uses UID and group 185.
Its cache volume must support writes by that group.

Grafana Alloy streams Pod stdout and stderr through the Kubernetes API and
forwards it to the bundled Loki service. Its service account can discover
Pods and read their logs across namespaces. Set `alloy.enabled=false` when
another collector handles Pod logs. Alloy uses no host mounts.

## Validation

Run the fetcher rendering and AWS scrape discovery regression tests (requires
Helm and Python with PyYAML):

```sh
uv run --with PyYAML python -m unittest discover -s tests -v
```

Render the chart with explicit overrides before wiring a cloud module:

```sh
helm template zipline charts/zipline-orchestration \
  --namespace zipline-system \
  --set global.customer_name=test-customer \
  --set global.version=test \
  --set database.host=postgres.example.com \
  --set compute.objectStore.bucket=test-bucket \
  --set compute.sparkDefaults.eventLogDir=test-bucket/spark-events \
  --set polaris.bootstrap.rbac.catalog.storage.type=S3 \
  --set orchestration.hub.image=ziplineai/hub \
  --set orchestration.hub.verticleClass=com.zipline.OrchestrationVerticle \
  --set orchestration.eval.image=ziplineai/eval
```
