#!/usr/bin/env bash
# Put a GCP Zipline stack into standby: scale every workload outside the
# GKE-managed namespaces to 0 so the cluster autoscaler drains the node pools,
# and destroy the Bigtable instance, which cannot go below one node. The GKE
# control plane, Cloud SQL and GCS stay. Online KV data in Bigtable is lost;
# upload jobs write it again after crucible-up.sh.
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
