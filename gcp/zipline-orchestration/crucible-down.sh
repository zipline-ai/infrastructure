#!/usr/bin/env bash
# Put a GCP Zipline stack into standby: scale every workload outside the
# GKE-managed namespaces to 0 so the cluster autoscaler drains the node pools,
# and destroy the Bigtable instance, which cannot go below one node. The GKE
# control plane, Cloud SQL and GCS stay. Before the delete, every Bigtable table
# is backed up and the backups are copied to BACKUP_INSTANCE, because a backup
# is deleted with its cluster; crucible-up.sh restores them. The copies expire
# after 29 days (a copy can live at most 720h past
# its source backup's start); after that, up starts with empty tables.
# While in standby the external-secrets and cert-manager webhooks are down, so
# any `tofu apply` that changes their resources fails; run crucible-up.sh first.
#
# Run from this directory after pull_crucible_config.sh gcp and tofu init.
# Needs a small always-on pool for kube-system (STANDBY_POOL) and min_count = 0
# on every other pool; see the README's Standby section.
# Usage: crucible-down.sh [cluster-name] [region] [project]
set -euo pipefail

CLUSTER="${1:-crucible-gke}"
REGION="${2:-us-central1}"
PROJECT="${3:-canary-443022}"
TOFU="${TOFU:-tofu}"
HERE="$(cd "$(dirname "$0")" && pwd)"

# Bigtable's admin API returns 429 when several backup operations land at once.
retry() {
  local attempt
  for attempt in 1 2 3 4 5; do
    "$@" && return 0
    sleep $((attempt * 15))
  done
  return 1
}
export KEEP_NAMESPACES="${KEEP_NAMESPACES:-kube-system gmp-system gmp-public gke-managed-system gke-managed-cim}"

export KUBECONFIG="${KUBECONFIG:-$(mktemp)}"
gcloud container clusters get-credentials "$CLUSTER" --region "$REGION" --project "$PROJECT" >/dev/null

"$HERE/../../standby-workloads.sh" down

# The GKE autoscaler will not remove a node running a kube-system pod that has
# no PodDisruptionBudget, so without these the system pool stays at 3 nodes.
# A pod covered by two PDBs cannot be evicted at all, so skip selectors that
# another PDB already uses.
existing=$(kubectl -n kube-system get pdb -o json \
  | jq -c '.items[] | select(.metadata.name | startswith("standby-") | not) | .spec.selector')
for d in $(kubectl -n kube-system get deploy -o jsonpath='{.items[*].metadata.name}'); do
  selector=$(kubectl -n kube-system get deploy "$d" -o json | jq -c '.spec.selector')
  if grep -qxF "$selector" <<<"$existing"; then
    continue
  fi
  existing+=$'\n'"$selector"
  kubectl -n kube-system apply -f - >/dev/null <<EOF
{"apiVersion":"policy/v1","kind":"PodDisruptionBudget","metadata":{"name":"standby-$d"},"spec":{"maxUnavailable":1,"selector":$selector}}
EOF
done
# cert-manager is at 0, so nothing cleans up its ACME solver pods, and a bare
# pod also blocks scale-down.
kubectl delete pods -A -l acme.cert-manager.io/http01-solver=true --wait=false >/dev/null 2>&1 || true

# Delete only the instance with gcloud. `tofu destroy -target` would also destroy
# everything that references it, including the hub helm release. tofu state
# still lists the instance; crucible-up.sh recreates it from there.
# BIGTABLE_INSTANCE lets callers without tofu state (e.g. CI) skip tofu.
instance="${BIGTABLE_INSTANCE:-$(cd "$HERE" && "$TOFU" output -raw bigtable_instance)}"
if gcloud bigtable instances describe "$instance" --project "$PROJECT" >/dev/null 2>&1; then
  BACKUP_INSTANCE="${BACKUP_INSTANCE:-zipline-canary-instance}"
  BACKUP_CLUSTER="${BACKUP_CLUSTER:-zipline-canary}"
  # Backup IDs are capped at 50 characters, so the prefix stays short.
  prefix="${BACKUP_PREFIX:-crucible-standby-}"
  start=$SECONDS
  for b in $(gcloud bigtable backups list --instance "$BACKUP_INSTANCE" --cluster "$BACKUP_CLUSTER" \
      --project "$PROJECT" --format='value(name.basename())' --filter="name~/backups/${prefix}"); do
    gcloud bigtable backups delete "$b" --instance "$BACKUP_INSTANCE" --cluster "$BACKUP_CLUSTER" \
      --project "$PROJECT" --quiet &
  done
  wait
  tables=$(gcloud bigtable instances tables list --instances "$instance" --project "$PROJECT" \
    --format='value(name.basename())')
  pids=()
  for t in $tables; do
    (
      # A failed earlier run can leave this backup behind on the source cluster.
      gcloud bigtable backups delete "${prefix}${t}" --instance "$instance" --cluster "${instance}-c1" \
        --project "$PROJECT" --quiet >/dev/null 2>&1 || true
      retry gcloud bigtable backups create "${prefix}${t}" --instance "$instance" --cluster "${instance}-c1" \
        --table "$t" --retention-period=30d --project "$PROJECT" --quiet
    ) &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do
    wait "$pid" || { echo "a Bigtable backup failed; not deleting $instance" >&2; exit 1; }
  done
  echo "created ${#pids[@]} Bigtable backups in $((SECONDS - start))s"
  # Copies run one at a time; parallel copies kept getting 429s. Bigtable
  # refuses to copy a backup that expires soon (1d failed), and a copy may
  # expire at most 720h after its source backup started, hence 30d and 29d.
  for t in $tables; do
    retry gcloud bigtable backups copy --project "$PROJECT" \
      --source-instance "$instance" --source-cluster "${instance}-c1" --source-backup "${prefix}${t}" \
      --destination-instance "$BACKUP_INSTANCE" --destination-cluster "$BACKUP_CLUSTER" \
      --destination-backup "${prefix}${t}" --retention-period=29d --quiet \
      || { echo "copying backup of $t failed; not deleting $instance" >&2; exit 1; }
  done
  # The instance cannot be deleted while it still holds backups.
  for t in $tables; do
    gcloud bigtable backups delete "${prefix}${t}" --instance "$instance" --cluster "${instance}-c1" \
      --project "$PROJECT" --quiet &
  done
  wait
  echo "backed up $(wc -w <<<"$tables") Bigtable tables to $BACKUP_INSTANCE in $((SECONDS - start))s"
  gcloud bigtable instances delete "$instance" --project "$PROJECT" --quiet
  echo "deleted Bigtable instance $instance"
fi

# STANDBY_POOL holds kube-system in standby and is the only pool left with nodes.
STANDBY_POOL="${STANDBY_POOL:-kube-system}"
echo "waiting for the autoscaler to drain every pool except $STANDBY_POOL..."
deadline=$((SECONDS + 1800))
while (( SECONDS < deadline )); do
  others=$(kubectl get nodes -l "cloud.google.com/gke-nodepool!=$STANDBY_POOL" --no-headers 2>/dev/null | wc -l)
  if (( others == 0 )); then
    echo "standby: only $STANDBY_POOL nodes left after ${SECONDS}s"
    exit 0
  fi
  sleep 30
done
echo "nodes still present after 30 minutes:" >&2
kubectl get nodes -L cloud.google.com/gke-nodepool >&2
exit 1
