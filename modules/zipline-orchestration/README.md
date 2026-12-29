# Zipline Orchestration Module

Installs the shared `charts/zipline-orchestration` chart.

This module is intentionally cloud-neutral. Cloud-specific roots pass one shared
`orchestration` object for common install inputs and a `provider_context` object
for cloud-specific values such as identity annotations, runtime environment,
object store settings, and Helm provider values. This module owns the merge
between those two inputs before rendering chart values.

Hub metrics default to Chronon's Prometheus reader on port `8905` in this shared
module/chart layer, so AWS and Azure wrappers inherit the same behavior. Set
`orchestration.hub.chronon_metrics_reader` or `orchestration.hub.metrics_port`
to override it.

The shared chart fixes Crucible compute to Spark 4 for every provider. The
module ignores legacy Spark, Flink, and History Server image fields, always
prepulls the Spark 4 image when prepulling is enabled, and derives Spark 4 Hub
and Eval tags from `orchestration.deployment.zipline_version`.

The module owns common Kubernetes installation mechanics:

- Namespace creation.
- Shared Kubernetes addons.
- Optional Docker Hub pull secret creation.
- Common Helm values for global metadata, database, ingress, compute defaults,
  auth, and Prometheus.
- The `helm_release`.
- Provider-neutral public ingress outputs, including
  `ingress_load_balancer_target`, for environment-specific DNS automation.

Provider-specific controllers such as the AWS Load Balancer Controller and cloud
identity bindings stay in cloud-specific wrappers. Shared controllers such as
External Secrets Operator are installed through the add-ons module.

Team compute namespaces are provisioned automatically when teams sync to the
Hub. There is no separate `orchestration.compute.team_namespaces_enabled`
setting. Set `orchestration.compute.rbac_create = false` only when the Hub's
namespace-provisioner permissions and shared compute ClusterRoles are managed
externally. The namespace template remains installed in that mode; see the
[chart's team namespace requirements](../../charts/zipline-orchestration/README.md#team-compute-namespaces).

To run with existing namespaces instead, set
`orchestration.compute.hub_manages_namespaces = false` and list every team's
namespace in `orchestration.compute.namespaces`. Terraform creates those
namespaces with their service accounts, RoleBindings and quotas, and the Hub
gets no rights to create namespaces or RoleBindings. The Spark and Flink roles
are unchanged.
Teams still sync, but a team without a listed namespace cannot run jobs.
Requires a Hub image that reads `CRUCIBLE_TEAM_NAMESPACE_PROVISIONING`.

## Scope compute RBAC to individual namespaces

When the chart manages compute RBAC, set
`orchestration.compute.hub_manages_namespaces = false` and list every team's
namespace in `orchestration.compute.namespaces`. Then add this map to
`orchestration.extra_values`.

```hcl
extra_values = [{
  compute = {
    rbac = { namespaced = true }
  }
}]
```

The chart creates a Role and RoleBinding for the Spark driver, Flink JobManager,
and compute submitter in each listed namespace. The Flink JobManager can read
Deployments and the operator manages them. Keep
`orchestration.compute.rbac_create` enabled so the chart creates the bindings.
Add new team namespaces to the list before those teams submit jobs.

## Upgrade to Helm provider v3

The orchestration and add-ons modules require `hashicorp/helm` 3.x. The
bundled AWS, existing EKS, Azure, and GKE roots already declare and configure
v3. In the root that manages your release, run `terraform init -upgrade`
(or `tofu init -upgrade`) to update the provider lock file, then review a
plan before applying to an existing release.

If you call either shared module from your own root, allow Helm provider 3.x
in that root's provider constraints and migrate any Helm provider
configuration and resources in that root. Helm v3 uses a `kubernetes = { ... }`
object, a `registries = [...]` list, and `set = [...]` lists on releases.
See the [Helm provider v3 upgrade guide](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/guides/v3-upgrade-guide).

## Supply an existing Polaris token signing Secret

The bundled AWS, existing EKS, Azure, and GKE roots generate the signing key
and pass it to this module. On upgrade, their Terraform state moves preserve
the existing key. Review the plan before applying and verify that it shows
the key moving to the new module address.

If you call this shared module directly, you can pass the signing key output
from `../zipline-polaris-token-broker-key` or point the module at an existing
Secret.

If an existing install calls this module directly and starts using the key
module, move the old key in state first. Otherwise Terraform creates a new key
and tokens Polaris already issued stop working. Add this to your root, with your
own module names:

```hcl
moved {
  from = module.zipline_orchestration.tls_private_key.polaris_token_broker
  to   = module.polaris_token_broker_key.tls_private_key.this
}
```

To use an existing Secret, add this argument to the module call.

```hcl
polaris_token_broker = {
  existing_secret_name = "polaris-token-broker"
}
```

Create the Secret in the Helm release namespace with `private.pem` containing
the PKCS#8 RSA private key and `public.pem` containing the matching X.509
SubjectPublicKeyInfo public key.

If Terraform already manages the same Secret, remove its resource instance
from state before changing the input. Otherwise the plan deletes the Secret. Run
`terraform state list` and pass the full address it shows, including the module
prefix, to `terraform state rm`. The address ends in
`kubernetes_secret_v1.polaris_token_broker` before you apply this upgrade, and in
`kubernetes_secret_v1.polaris_token_broker[0]` after it.
Then set `existing_secret_name` and verify the plan preserves the Secret.
Keep the same key pair if previously issued tokens must remain valid.

## Use pre-existing compute namespaces

Set `orchestration.compute.hub_manages_namespaces = false` and list the
namespaces and their teams in `orchestration.compute.namespaces`. Create
each namespace before applying, with labels `zipline.ai/namespace-type=compute`
and `zipline.ai/team` set to its team. Then add this map to
`orchestration.extra_values`.

```hcl
extra_values = [{
  compute = {
    createNamespaces = false
  }
}]
```

The chart continues to install service accounts, RoleBindings, and any
configured quotas and limits inside those namespaces.

If the current Helm release manages these namespaces, use two upgrades.
First add `retainNamespaces = true` under `compute` and keep
`createNamespaces = true`. Apply, then verify with
`helm get manifest <release> -n <release-namespace>` that each compute
Namespace has the `helm.sh/resource-policy: keep` annotation. After that,
set `createNamespaces = false` and apply again. Switching directly can
delete the Helm-managed namespaces and the workloads inside them.

## Data Explorer

Data Explorer is disabled by default. Add this field to the existing
`orchestration` object in each environment's tfvars to enable it:

```hcl
orchestration = {
  # Existing deployment and other settings...
  data_explorer = {
    enabled = true
  }
}
```

Set `enabled = false` or omit `data_explorer` to disable the UI feature,
StarRocks Helm release (operator and cluster), and catalog initialization job.
This setting takes precedence over additional Helm values so the UI and
StarRocks deployment stay consistent. Polaris remains available for other services.

For existing deployments, set `enabled = true` before applying to retain
Data Explorer. Applying with the default `false` removes the existing StarRocks
release. A Terraform state migration preserves the release when enabled.

Zipline's namespace and every team's job namespace enforce the Restricted Pod
Security Standard by default (`pod-security.kubernetes.io/enforce = "restricted"`
in `install.namespace_labels` and `compute.namespace_defaults.labels`). Your own
labels are merged on top; set that key to another level to opt out. A
`compute.namespaces` entry's own labels override `compute.namespace_defaults`.

If you set `conf_repo.url`, Zipline's namespace defaults to `baseline` instead.
The sandbox runs each user's code as a separate Unix user, which Restricted
blocks. Job namespaces stay Restricted. Do not set the label to `restricted` in
`install.namespace_labels` with the sandbox on: its pods are then rejected.

Under Restricted, StarRocks FE and CN run as non-root without capabilities, and a
`MutatingAdmissionPolicy` adds the seccomp profile the StarRocks operator cannot
set. The policy needs Kubernetes 1.36 and permission to create cluster-scoped
objects. To keep StarRocks as before, set
`pod-security.kubernetes.io/enforce = "baseline"` in `install.namespace_labels`;
StarRocks follows that label. Setting `data_explorer.restricted_pod_security = false`
alone is not enough: the namespace still enforces Restricted and rejects the FE
and CN pods.

## Use a client-managed ingress controller

Merge these settings into your existing `orchestration` input on AWS, Azure,
or GKE:

```hcl
orchestration = {
  ingress = {
    external_controller = true
    domain              = "zipline.example.com"
  }
}
```

Set `domain` to the hostname clients use over HTTPS. Zipline uses it to build
public URLs. Terraform skips the controller Service lookup, and the chart
skips ingress-nginx, Zipline's Ingress resources, the ingress ClusterIssuer,
and the Job that discovers the bundled load balancer address. GKE also skips
reserving an IP for the bundled controller. Use your controller's endpoint for
DNS. The Terraform outputs for the bundled load balancer are empty in this mode.

Create routes in your controller to the following Services in
`orchestration.install.namespace` (default `zipline-system`). These paths match
the chart defaults. If you change a path through Helm values, configure the
same path on your controller.

| Public path | Backend Service and port | Forwarding |
| --- | --- | --- |
| `/` | `orchestration-ui-service:80` | Preserve the path. |
| `/services/hub` | `orchestration-hub-service:80` | Strip the prefix. |
| `/services/eval` | `eval-service:80` | Strip the prefix. |
| `/services/fetcher` | `fetcher-service:80` | Strip the prefix. Add this route when Fetcher is enabled. |
| `/spark-history` | `spark-history-server:18080` | Strip the prefix on requests and add it back to backend redirects. |
| `/services/catalog` | `polaris-service:8181` | Map this prefix to `/api/catalog` if clients need public catalog access. |

Configure TLS and any route-level authentication in your controller. If Zipline
auth is enabled and users access Hub through a browser session, configure your
controller to forward-auth against `/auth/forward` on
`orchestration-ui-service:80`. Pass through the request's session cookie and
`Authorization` header, forward the returned `Authorization` header to Hub,
and route rejected browser sessions to the UI sign-in page. Preserve bearer
authentication for API clients.

When migrating an existing deployment, test your routes and TLS against the
client-managed endpoint before switching DNS and applying the opt-in setting.
The apply removes the bundled controller and routes. On GKE, it also releases
the Terraform-reserved ingress address if one was created for that controller.

## Pull from a private registry

Copy everything in [`images.json`](../../images.json) to your registry, then
set `orchestration.registry` to the same target:

```bash
zipline admin install aws --release <zipline_version> --images-file images.json \
  --registry 123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline
```

```hcl
orchestration = {
  registry = "123456789012.dkr.ecr.us-west-2.amazonaws.com/zipline"
}
```

Use the same release as `orchestration.deployment.zipline_version`. Charts
install from `oci://<registry>/charts/<name>`. Images pull from
`<registry>/<source path>`, for example `<registry>/ziplineai/spark` or
`<registry>/library/mysql`. Images set explicitly with the fields below still
win. If the registry is not ECR, run `helm registry login` before applying, and
give the cluster pull access to the registry.

To change a chart version, edit it in `images.json`. The
`orchestration.values.starrocks.chartVersion` and `aws.karpenter.version`
inputs were removed and now fail the plan.

The Flink operator and Karpenter charts are unmodified copies in
[`charts/`](../../charts), so installs don't depend on their download servers,
which sometimes refuse requests. To upgrade one, change its version in
`images.json`, delete its folder, and pull the new version from the repository
root:

```bash
helm pull flink-kubernetes-operator --version <version> --untar --untardir charts \
  --repo https://archive.apache.org/dist/flink/flink-kubernetes-operator-<version>/
helm pull oci://public.ecr.aws/karpenter/karpenter --version <version> --untar --untardir charts
```

## Override workload images

Use the same `orchestration` input in your AWS, Azure, or GKE `.tfvars` file.
Merge the fields you need into your existing configuration. Omitted fields use
the deployment defaults.

```hcl
orchestration = {
  hub     = { image = "registry.example.com/zipline/hub" }
  eval    = { image = "registry.example.com/zipline/eval" }
  ui      = { image = "registry.example.com/zipline/web-ui" }
  fetcher = { image = "registry.example.com/zipline/chronon-fetcher" }

  compute = {
    spark_image          = "registry.example.com/zipline/spark:nightly"
    flink_image          = "registry.example.com/zipline/flink:1.20.3-spark4"
    history_server_image = "registry.example.com/zipline/spark:nightly"
    image_prepull_images = ["registry.example.com/zipline/spark:nightly"]
  }

  starrocks = {
    feImage = { repository = "registry.example.com/starrocks/fe-ubuntu", tag = "4.1.3" }
    cnImage = { repository = "registry.example.com/starrocks/cn-ubuntu", tag = "4.1.3" }
  }
}
```

Use repository names for Hub, Eval, UI, and Fetcher. UI and Fetcher use
`orchestration.deployment.zipline_version` as their tag. Hub and Eval use the
Spark 4 variant of that tag. Use Spark 4-compatible compute images. Compute image fields
take full image references. The history server and cost export use
`spark_image` by default. The pre-pull DaemonSet includes `spark_image` and
any additional images listed in `image_prepull_images`.

For the remaining workload and helper images, add a map with the relevant Helm
keys to `orchestration.extra_values`. These values layer on top of the wrapper's
cloud defaults. For example:

```hcl
extra_values = [{
  compute = {
    warmPool     = { image = "registry.example.com/pause:3.9" }
    imagePrepull = { pauseImage = "registry.example.com/pause:3.9" }
    loki         = { image = "registry.example.com/grafana/loki:3.4.2" }
  }
  orchestration = {
    setHubBaseUrl = { image = "registry.example.com/alpine/k8s:1.28.3" }
  }
  costExport       = { kubectlImage = "registry.example.com/alpine/k8s:1.28.3" }
  nodepoolExporter = { image = "registry.example.com/python:3.12-slim" }
  starrocks = {
    mysqlImage = "registry.example.com/mysql:8.0"
  }
  polaris = {
    image    = { repository = "registry.example.com/apache/polaris" }
    database = { initImage = "registry.example.com/postgres:16" }
    bootstrap = {
      image = { repository = "registry.example.com/apache/polaris-admin-tool" }
      rbac  = { image = { repository = "registry.example.com/python" } }
    }
  }
}]
```

Set `tag` alongside a Polaris image's `repository` to override its version.
The Polaris bootstrap image inherits the Polaris server tag when its own tag is
empty.

Set `orchestration.sandbox.image` to the Sandbox repository and
`orchestration.sandbox.egress.image` to the full egress proxy image reference
when you deploy Sandbox.

## Pin workload images by digest

Add a map to `orchestration.extra_values` with a `digest` on any of
`orchestration.hub`, `orchestration.eval`, `orchestration.ui`,
`orchestration.fetcher`, or `orchestration.sandbox`. For example, to pin Hub,
replace the example digest with the digest of your Hub image.

```hcl
extra_values = [{
  orchestration = {
    hub = {
      digest = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    }
  }
}]
```

Keep the existing image repository setting. The chart renders the pinned
image as `repository@sha256:…`. A digest takes precedence over
`global.version` for that workload. Workloads without a digest still use
their normal tags, including the Spark 4 tag suffix for Hub and Eval.

## Supply existing Polaris credential Secrets

Create the Secrets in the Helm release namespace before applying the deployment.
In your `.tfvars`, add this map to the existing `orchestration.extra_values`
list. Each `create = false` tells the chart to use the named Secret.

```hcl
extra_values = [{
  polaris = {
    bootstrap = {
      credentialsSecret = {
        create = false
        name   = "polaris-bootstrap-credentials"
        key    = "credentials"
      }
      runtimeClient = {
        credentialsSecret = {
          create = false
          name   = "polaris-client-credentials"
          key    = "OC_CREDENTIAL"
        }
      }
    }
  }
}]
```

You can supply either Secret independently. Omit the other
`credentialsSecret` block to keep chart-managed creation for that Secret.

- The bootstrap Secret's `credentials` key contains one line in the form
  `realm,client-id,client-secret`.
- The runtime Secret's `OC_CREDENTIAL` key contains `client_id:client_secret`.
  On a fresh install, the bootstrap job creates the configured runtime principal
  (default `chronon`) and sets its credential in Polaris from the Secret. On later
  runs, it checks whether the credential can obtain a token and resets it if needed.
  Keep Polaris's `ENABLE_CREDENTIAL_RESET` feature enabled (the default).
  Keep the runtime Secret name and key shown here when using the AWS or GCP
  wrapper, which configures its credential export using those defaults.

## Use a client-managed Loki-compatible backend

Merge the following into your existing AWS, Azure, or GKE `.tfvars`:

```hcl
orchestration = {
  logging = {
    loki_query_url = "https://logs.example.com"
  }
}
```

Set `loki_query_url` to the base URL. Hub and UI append
`/loki/api/v1/query_range`. The endpoint must be reachable from their pods
and support GET and POST range queries with LogQL. Put the endpoint behind
client-managed network controls or a gateway that supplies any upstream
authentication and tenant headers. Remove any manual `LOKI_URL` environment
override so Hub and UI use the configured endpoint.

Zipline skips the bundled Loki and Alloy when this setting is present.
Configure your collector to send Hub and compute pod logs to your backend
before switching. Preserve the Kubernetes stream labels `namespace`, `pod`,
and `container`, the `app` and `component` labels for Flink, and the
`chronon_job_id` and `spark_role` labels where present. Extract `workflowId`
and `stepId` from Hub log entries as structured metadata so the built-in
workflow and step filters continue to work.

When migrating a deployment, verify that the external backend receives logs
with these labels. Back up or migrate any history you need before applying:
Helm removes the bundled Loki resources, including its PVC if one was created.
After applying, verify that Hub and UI can retrieve job logs and that the UI
can retrieve workflow and step logs. Omit the setting to use bundled logging.
