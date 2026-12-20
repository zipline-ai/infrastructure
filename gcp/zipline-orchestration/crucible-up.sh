#!/usr/bin/env bash
# Bring a GCP Zipline stack out of standby (see crucible-down.sh): recreate
# Bigtable and its tables, start restoring each table from its standby backup
# in BACKUP_INSTANCE, restore the workloads, and wait until the hub rollout is
# ready (its readiness probe is /ping). Table restores run in the background and
# usually finish after the hub is ready; until then reads of those tables fail.
#
# Run from this directory after pull_crucible_config.sh gcp and tofu init.
# Usage: crucible-up.sh [--lookback-days N] [cluster-name] [region] [project]
#   --lookback-days N  the cost-export run started on up covers the last N days
#                      instead of the schedule's own lookback (e.g. after a long standby).
set -euo pipefail

if [[ "${1:-}" == "--lookback-days" ]]; then
  export RUN_NOW_LOOKBACK_DAYS="${2:?--lookback-days needs a number}"
  shift 2
fi

CLUSTER="${1:-crucible-gke}"
REGION="${2:-us-central1}"
PROJECT="${3:-canary-443022}"
TOFU="${TOFU:-tofu}"
HUB_NAMESPACE="${HUB_NAMESPACE:-zipline-system}"
HUB_DEPLOYMENT="${HUB_DEPLOYMENT:-zipline-orchestration-hub}"
TIMEOUT_SECONDS="${TIMEOUT_SECONDS:-900}"
HERE="$(cd "$(dirname "$0")" && pwd)"

# -target also creates what the targets depend on (the instance) but never
# what depends on them, so helm releases are left alone.
(cd "$HERE" && "$TOFU" apply -input=false -auto-approve \
  -target=google_bigtable_app_profile.groupby_ingest \
  -target=google_bigtable_gc_policy.kv \
  -target=google_bigtable_gc_policy.table_partitions)

instance=$(cd "$HERE" && "$TOFU" output -raw bigtable_instance)
BACKUP_INSTANCE="${BACKUP_INSTANCE:-zipline-canary-instance}"
BACKUP_CLUSTER="${BACKUP_CLUSTER:-zipline-canary}"
prefix="${BACKUP_PREFIX:-crucible-standby-}"
backups=$(gcloud bigtable backups list --instance "$BACKUP_INSTANCE" --cluster "$BACKUP_CLUSTER" \
  --project "$PROJECT" --format='value(name.basename())' --filter="name~/backups/${prefix}")
# Restore needs the destination table to be absent, so drop the empty table
# tofu just created. The backup carries the same column families and GC rules.
for b in $backups; do
  t="${b#"$prefix"}"
  (
    gcloud bigtable instances tables delete "$t" --instance "$instance" --project "$PROJECT" --quiet >/dev/null 2>&1 || true
    gcloud bigtable instances tables restore --project "$PROJECT" \
      --source="projects/$PROJECT/instances/$BACKUP_INSTANCE/clusters/$BACKUP_CLUSTER/backups/$b" \
      --destination="$t" --destination-instance="$instance" --async --quiet
  ) &
done
wait
if [[ -n "$backups" ]]; then
  echo "started Bigtable restores; check progress with:"
  echo "  gcloud bigtable operations list --instance $instance --project $PROJECT"
else
  echo "no standby backups in $BACKUP_INSTANCE; starting with empty Bigtable tables"
fi

export KUBECONFIG="${KUBECONFIG:-$(mktemp)}"
gcloud container clusters get-credentials "$CLUSTER" --region "$REGION" --project "$PROJECT" >/dev/null

"$HERE/../../standby-workloads.sh" up

echo "waiting for the hub..."
if ! kubectl -n "$HUB_NAMESPACE" rollout status "deployment/$HUB_DEPLOYMENT" --timeout="${TIMEOUT_SECONDS}s"; then
  kubectl -n "$HUB_NAMESPACE" get pods -o wide >&2
  exit 1
fi
echo "hub ready after ${SECONDS}s"
