# EMR-default + Crucible test stack (infratest)

Test-only. Reproduces a customer hub that defaults to EMR Serverless and routes single confs to
Crucible (`IN_CLUSTER_COMPUTE_ENABLED` in conf `env_vars`). Used for platform#1578 (Crucible UI
links on EMR-default hubs) and the per-backend log setup. Do not merge this branch.

What differs from `main`:
- `aws/zipline-orchestration/emr-test.tf`: EMR Serverless app, execution role, hub EMR policy.
- `templates/orchestration-hub.yaml`: hub default `IN_CLUSTER_COMPUTE_ENABLED` = `"false"`.
- `templates/orchestration-ui.yaml`: removed the Loki-only `LOG_SERVICE_ENGINE_PROFILE` line.
- Config (git-ignored) in `s3://infratest-opentofu-state/config/emrdefault/`: `customer_name =
  "emrdefault"`, `kv_table_prefix = "emrdefault_"`, state key `emrdefault/zipline-orchestration-state`,
  `zipline_version = "1.32.0"`, EMR hub env, minimal UI log env, `zipline-test` namespace.

## Bring up (about 30 min)

```bash
git clone https://github.com/zipline-ai/infrastructure.git && cd infrastructure
git checkout kumarteja/emrdefault-test
export AWS_PROFILE=zipline-test   # account 469511672851, after `aws login`
INFRATEST_PROFILE=zipline-test INFRATEST_CONFIG_PREFIX=config/emrdefault ./pull_infratest_config.sh aws
cd aws/zipline-orchestration
tofu init -backend-config=backend.hcl && tofu apply
aws eks update-kubeconfig --name emrdefault-eks --region us-west-2 --alias emrdefault-eks
```

To bump the release, change `zipline_version` in `infratest.auto.tfvars` and push it back with
`push_infratest_config.sh` (same env vars).

## Sample repo and jobs

```bash
python3 -m venv /tmp/zcli && /tmp/zcli/bin/pip install "zipline-ai==<release>"
URL=http://$(kubectl --context emrdefault-eks -n zipline-system get svc \
  zipline-orchestration-ingress-nginx-ui-controller -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
TOK=$(grep -oP 'dockerhub_token\s*=\s*"\K[^"]+' infratest.auto.tfvars)
/tmp/zcli/bin/zipline admin install aws --api-token "$TOK" --release <release> --artifact-prefix s3://zipline-emrdefault-artifacts < /dev/null
mkdir run && cd run && /tmp/zcli/bin/zipline admin init aws --customer-id emrdefault --region us-west-2 --url "$URL" --email nightly-e2e@zipline.ai < /dev/null
```

- Crucible job: add `env_vars=EnvironmentVariables(common={"IN_CLUSTER_COMPUTE_ENABLED": "true"})`
  to `staging_queries/test/checkouts_import.py` `v1`, then `zipline compile` and
  `zipline hub backfill compiled/staging_queries/test/checkouts_import.v1__0 --start-ds <day> --end-ds <day> -y`.
- EMR job: the sample team writes to in-cluster Polaris, which EMR can't reach. Use a copy of that
  staging query with `output_namespace="emrdefault_emrtest"`, `GlueConfiguration` from
  `ai.chronon.repo.spark_catalog_confs` (warehouse `s3://zipline-emrdefault-warehouse/data/emrtest/`),
  and env `IN_CLUSTER_COMPUTE_ENABLED=false`, `SPARK_CLUSTER_NAME=zipline-emr-emrdefault`.
  Create the Glue database first: `aws glue create-database --database-input '{"Name":"emrdefault_emrtest"}'`.
  The hub forwards `OC_CREDENTIAL_VAULT_URI` to EMR jobs; `emr-test.tf` grants the EMR role read on it.

## Testing a hub change

No Docker here: overlay the hub jar onto the release image and push to ECR in this account.

```bash
./mill 'aws[2.13.17].assembly'      # in a platform checkout of v<release> + your commit
mkdir -p o/app && cp out/aws/2.13.17/assembly.dest/out.jar o/app/aws_orchestration_deploy.jar
tar --owner=0 --group=0 -cf layer.tar -C o app
aws ecr create-repository --repository-name zipline-dev/hub-aws   # once
crane append -b ziplineai/hub-aws:<release>-spark4 -f layer.tar \
  -t 469511672851.dkr.ecr.us-west-2.amazonaws.com/zipline-dev/hub-aws:<tag>
kubectl --context emrdefault-eks -n zipline-system set image deploy/zipline-orchestration-hub \
  orchestration-hub=469511672851.dkr.ecr.us-west-2.amazonaws.com/zipline-dev/hub-aws:<tag>
```

UI in the sandbox browser: `kubectl --context emrdefault-eks -n zipline-system port-forward
service/zipline-orchestration-ingress-nginx-ui-controller 8088:80`, then http://localhost:8088.

## Tear down

```bash
cd aws/zipline-orchestration && tofu destroy
aws ecr delete-repository --repository-name zipline-dev/hub-aws --force
aws glue delete-database --name emrdefault_emrtest
```

Afterwards, check for leftovers: `emrdefault_*` DynamoDB tables, `/aws/eks/emrdefault-eks/*` log
groups, and VPC ENIs left by the CNI.
