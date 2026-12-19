#!/usr/bin/env bash
# Bring a GCP Zipline stack out of standby (see crucible-down.sh): recreate
# Bigtable and its tables, restore the workloads, and wait until the hub
# rollout is ready (its readiness probe is /ping).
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

export KUBECONFIG="${KUBECONFIG:-$(mktemp)}"
gcloud container clusters get-credentials "$CLUSTER" --region "$REGION" --project "$PROJECT" >/dev/null

"$HERE/../../standby-workloads.sh" up

echo "waiting for the hub..."
if ! kubectl -n "$HUB_NAMESPACE" rollout status "deployment/$HUB_DEPLOYMENT" --timeout="${TIMEOUT_SECONDS}s"; then
  kubectl -n "$HUB_NAMESPACE" get pods -o wide >&2
  exit 1
fi
echo "hub ready after ${SECONDS}s"
