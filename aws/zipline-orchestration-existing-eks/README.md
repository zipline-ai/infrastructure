# Zipline on an existing EKS cluster

Use this Terraform root when you already operate EKS and the AWS services
Zipline needs. Both the Kubernetes and Helm providers use the same explicitly
selected kubeconfig context. The root calls the shared Zipline orchestration
module to install the Helm release and its Kubernetes resources. The EKS
cluster, networking, IAM, database, S3 buckets, and DNS stay under your
management.

## Before applying

- Configure an EKS kubeconfig with an authentication method available to the
  OpenTofu runner. The identity must be able to install the selected Kubernetes
  resources, including cluster-scoped RBAC and CRDs. The runner needs access to
  the cluster API and the chart repositories for enabled Helm releases.
- Create the installation namespace and a Kubernetes Secret for the Postgres
  credentials. The example expects `zipline-system/db-credentials` with
  `username` and `password` keys. Provision the Zipline database named in
  `orchestration.database`. The Polaris bootstrap uses the same Postgres
  instance and creates its own database by default. Grant the configured user
  the required database creation permissions or provision the Polaris database
  yourself and configure `orchestration.values.polaris.database` accordingly.
- Provide the artifact and warehouse buckets and a working storage class. The
  example uses `gp3` for the History Server and Loki volumes.
- Set up IAM for the Hub and compute workloads. Replace the example IRSA role
  ARNs with roles that trust the EKS OIDC provider and the corresponding service
  accounts. The Hub uses `zipline-system/orchestration-sa`. Spark uses
  `spark-operator-spark` in each compute namespace. If you use Flink, configure
  its `flink` account there too. Grant access to the buckets and any other AWS
  services used by your jobs. The Polaris storage role must trust the
  orchestration role to assume it with the configured external ID and grant
  access to the catalog's S3 locations.
- Review the add-on settings. The example uses pre-created database credentials,
  so it skips External Secrets Operator and ExternalSecret resources. It also
  skips cert-manager, Metrics Server, Flink Operator, and KubeRay. Supply the
  operators you need or enable their releases in `orchestration.addons`. The
  application chart still installs its bundled Spark Operator subchart.
- For a private registry, copy `images.json` to it and set `orchestration.registry`.
  See [Pull from a private registry](../../modules/zipline-orchestration/README.md#pull-from-a-private-registry).
  This root has no AWS provider, so also point `hub.image` and `eval.image` at
  `<registry>/ziplineai/hub-aws` and `<registry>/ziplineai/eval-aws`, add
  `CRUCIBLE_FLINK_JAR_DOWNLOAD_IMAGE = "<registry>/amazon/aws-cli:<tag in images.json>"`
  to `hub_env`, and run `helm registry login` before applying.

## Job secrets

Jobs read secrets from Kubernetes Secrets mounted in their own namespace, so the
Hub never holds them and no secret value appears in a SparkApplication,
FlinkDeployment, driver ConfigMap or operator log. The example does this for the
Polaris credential:

- Mount each Secret whole at `/mnt/secrets/<secret-name>` through
  `CRUCIBLE_SPARK_ADMIN_CONF` (`spark.kubernetes.driver.secrets.<name>` and
  `spark.kubernetes.executor.secrets.<name>`) and `CRUCIBLE_FLINK_ADMIN_CONF`
  (`kubernetes.secrets`, comma-separated `<name>:/mnt/secrets/<name>` for several).
  Each key becomes a file, e.g. `/mnt/secrets/polaris-client-credentials/OC_CREDENTIAL`.
- Point the placeholder at the file in `hub_env`:
  `OC_CREDENTIAL_VAULT_URI = "file:///mnt/secrets/polaris-client-credentials/OC_CREDENTIAL"`.
  The Hub forwards the ref and leaves `{OC_CREDENTIAL}` in the job conf; the job reads the file.
  Do not also put `OC_CREDENTIAL` itself in `hub_env`, or the Hub fills the value into job specs.
- Create the Secret in every compute namespace that runs jobs (the chart creates
  `polaris-client-credentials` only in `zipline-system`). Job service accounts need no RBAC on Secrets:
  the kubelet mounts them.
- After a rotation, update the Secret in each compute namespace (by hand, with your automation, or with
  External Secrets). The kubelet rewrites the mounted file within about two minutes, and running jobs pick
  the new value up the next time they resolve it, including when Flink restarts tasks, without a redeploy.
  Never mount with `subPath`: those files are not refreshed.
- If you also set the Redis IAM settings below, merge both into the same `CRUCIBLE_SPARK_ADMIN_CONF` and
  `CRUCIBLE_FLINK_ADMIN_CONF` maps; `hub_env` holds one entry per name.

This needs a Zipline release that resolves `file://` refs.

## Fetcher and Redis with IAM auth

To use an ElastiCache (Valkey or Redis OSS) cluster that signs in with IAM
instead of DynamoDB, set these instead of the DynamoDB settings. Use your
cluster endpoint, ElastiCache user ID and cache name, and set
`REDIS_IAM_SERVERLESS` to `"true"` only for a serverless cache. This needs a
Zipline release with `REDIS_CREDENTIALS_PROVIDER` support.

```hcl
  hub_env = [
    { name = "KV_STORE_TYPE", value = "redis" },
    { name = "REDIS_CLUSTER_NODES", value = "my-cache-abc123.serverless.use1.cache.amazonaws.com:6379" },
    { name = "REDIS_USE_SSL", value = "true" },
    { name = "REDIS_CREDENTIALS_PROVIDER", value = "ai.chronon.integrations.aws.ElastiCacheIamCredentialsProvider" },
    { name = "REDIS_USERNAME", value = "zipline" },
    { name = "REDIS_IAM_CACHE_NAME", value = "my-cache" },
    { name = "REDIS_IAM_SERVERLESS", value = "true" },
    # Spark drivers and executors (including the bulk loader) read the same settings from their env.
    {
      name = "CRUCIBLE_SPARK_ADMIN_CONF"
      value = jsonencode({
        "spark.kubernetes.driverEnv.REDIS_CREDENTIALS_PROVIDER" = "ai.chronon.integrations.aws.ElastiCacheIamCredentialsProvider"
        "spark.kubernetes.driverEnv.REDIS_USERNAME"             = "zipline"
        "spark.kubernetes.driverEnv.REDIS_IAM_CACHE_NAME"       = "my-cache"
        "spark.kubernetes.driverEnv.REDIS_IAM_SERVERLESS"       = "true"
        "spark.executorEnv.REDIS_CREDENTIALS_PROVIDER"          = "ai.chronon.integrations.aws.ElastiCacheIamCredentialsProvider"
        "spark.executorEnv.REDIS_USERNAME"                      = "zipline"
        "spark.executorEnv.REDIS_IAM_CACHE_NAME"                = "my-cache"
        "spark.executorEnv.REDIS_IAM_SERVERLESS"                = "true"
      })
    },
    # Flink JobManagers and TaskManagers likewise.
    {
      name = "CRUCIBLE_FLINK_ADMIN_CONF"
      value = jsonencode({
        "containerized.master.env.REDIS_CREDENTIALS_PROVIDER"      = "ai.chronon.integrations.aws.ElastiCacheIamCredentialsProvider"
        "containerized.master.env.REDIS_USERNAME"                  = "zipline"
        "containerized.master.env.REDIS_IAM_CACHE_NAME"            = "my-cache"
        "containerized.master.env.REDIS_IAM_SERVERLESS"            = "true"
        "containerized.taskmanager.env.REDIS_CREDENTIALS_PROVIDER" = "ai.chronon.integrations.aws.ElastiCacheIamCredentialsProvider"
        "containerized.taskmanager.env.REDIS_USERNAME"             = "zipline"
        "containerized.taskmanager.env.REDIS_IAM_CACHE_NAME"       = "my-cache"
        "containerized.taskmanager.env.REDIS_IAM_SERVERLESS"       = "true"
      })
    },
  ]

  fetcher_env = [
    { name = "PROVIDER", value = "AWS" },
    { name = "KV_STORE_TYPE", value = "redis" },
    { name = "REDIS_CLUSTER_NODES", value = "my-cache-abc123.serverless.use1.cache.amazonaws.com:6379" },
    { name = "REDIS_USE_SSL", value = "true" },
    { name = "REDIS_CREDENTIALS_PROVIDER", value = "ai.chronon.integrations.aws.ElastiCacheIamCredentialsProvider" },
    { name = "REDIS_USERNAME", value = "zipline" },
    { name = "REDIS_IAM_CACHE_NAME", value = "my-cache" },
    { name = "REDIS_IAM_SERVERLESS", value = "true" },
    { name = "AWS_STS_REGIONAL_ENDPOINTS", value = "regional" },
  ]
```

- Grant `elasticache:Connect` to the roles of `zipline-system/orchestration-sa`
  (Hub and fetcher) and of the Spark and Flink service accounts, on the cache
  (`arn:aws:elasticache:<region>:<account>:serverlesscache:<name>`, or
  `replicationgroup:<name>`) and the user
  (`arn:aws:elasticache:<region>:<account>:user:<user-id>`).
- The ElastiCache user's authentication type must be IAM, and the cache must use
  TLS. The token names the region from `AWS_REGION`; set `REDIS_IAM_REGION` if
  the cache is in a different region from the pods.
- Each client signs a 15-minute token for every new connection. ElastiCache
  closes IAM connections after 12 hours and clients reconnect with a fresh token.

## Fetcher and DynamoDB

The example enables Fetcher with DynamoDB in the configured AWS region. Set
`KV_TABLE_PREFIX` and `KV_ENABLE_TTL` consistently in `hub_env` and
`fetcher_env`.

- Provide the DynamoDB metadata and partition tables before applying. With the
  example prefix, use `EXAMPLE_CHRONON_METADATA` and `EXAMPLE_TABLE_PARTITIONS`.
  Both use `keyBytes` as a binary partition key. Enable `ttl` on the metadata
  table if `KV_ENABLE_TTL` is true. Provision or populate the online feature
  tables for the features you plan to fetch.
- Fetcher uses the same `zipline-system/orchestration-sa` identity as the Hub.
  Grant its IAM role DynamoDB access to the metadata and online feature tables.
  Grant the compute roles the DynamoDB permissions needed to materialize
  feature data. Ensure pods can reach DynamoDB and STS from the cluster.
- When using a client-managed ingress, route `/services/fetcher` to
  `fetcher-service:80` with the path prefix stripped.
- The chart uses `ziplineai/chronon-fetcher` by default, or the mirror configured
  by `orchestration.registry`. If your mirror uses a different repository
  path, set `orchestration.fetcher.image` to the repository. The chart appends
  `orchestration.deployment.zipline_version` as the tag.

If you deploy without an online store, set `deployment.deploy_fetcher = false`
inside `orchestration`.

## JSON logs

`CHRONON_LOG_FORMAT=json` makes Zipline log one JSON object per line, with the stack trace inside the same line. Use it when a log agent routes or filters pod logs line by line. Set it on the Hub, which passes it on to the Spark and Flink jobs it submits, and on the Fetcher:

```hcl
hub_env = [
  # ...
  { name = "CHRONON_LOG_FORMAT", value = "json" },
]

fetcher_env = [
  # ...
  { name = "CHRONON_LOG_FORMAT", value = "json" },
]
```

Each line has `@timestamp`, `level`, `severity`, `logger_name`, `thread_name`, `message` and, for errors, `stack_trace`. Lines that can print entity keys, feature values or raw events use `logger_name` `ai.chronon.user_data`. By default they only appear with a job's debug flag on, so a pipeline that must keep user data out can drop that logger. The Zipline UI reads both formats.

The Flink UI's log tab keeps showing plain text. Leaving the variable unset keeps plain-text logs everywhere.

## Deploy

From this directory, copy the example and replace the sample values:

```shell
cp terraform.tfvars.example terraform.tfvars
```

Set `kubeconfig_path` and `kubeconfig_context` to the intended cluster. Verify
access using the same file and context:

```shell
kubectl --kubeconfig ~/.kube/config --context customer-eks get namespaces
```

Initialize, review the proposed Kubernetes and Helm changes, then apply:

```shell
tofu init
tofu plan
tofu apply
```

The example uses local state. Configure a dedicated remote backend before
applying if you need shared state.

With `orchestration.ingress.external_controller = true`, configure your
controller, DNS, TLS, and access policy separately. Follow the [client-managed
ingress route requirements](../../modules/zipline-orchestration/README.md#use-a-client-managed-ingress-controller).
The ingress load balancer output is empty in this mode. Use the endpoint
published by your controller for DNS.

Inspect the namespace from `tofu output -raw namespace` and verify the Hub, UI,
Polaris, and Fetcher pods are ready. Verify HTTPS through your controller,
check `/services/fetcher/ping`, and fetch a known feature to verify DynamoDB
access. Submit a test Spark job to check compute identity and S3 access.

## Validate the example

Run the mocked plan from this directory after `tofu init`:

```shell
tofu test -var-file=terraform.tfvars.example
```

The test uses mocked Kubernetes and Helm providers and does not connect to a
cluster.
