#!/usr/bin/env bash
# Bring an AWS Zipline stack out of standby (see crucible-down.sh) and wait
# until the hub rollout is ready (its readiness probe is /ping).
#
# Usage: crucible-up.sh [--lookback-days N] [cluster-name] [region]
#   --lookback-days N  the cost-export run started on up covers the last N days
#                      instead of the schedule's own lookback (e.g. after a long standby).
set -euo pipefail

if [[ "${1:-}" == "--lookback-days" ]]; then
  export RUN_NOW_LOOKBACK_DAYS="${2:?--lookback-days needs a number}"
  shift 2
fi

CLUSTER="${1:-crucible-eks}"
REGION="${2:-us-west-2}"
HUB_NAMESPACE="${HUB_NAMESPACE:-zipline-system}"
HUB_DEPLOYMENT="${HUB_DEPLOYMENT:-zipline-orchestration-hub}"
TIMEOUT_SECONDS="${TIMEOUT_SECONDS:-600}"
HERE="$(cd "$(dirname "$0")" && pwd)"

export KUBECONFIG="${KUBECONFIG:-$(mktemp)}"
aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" --kubeconfig "$KUBECONFIG" >/dev/null

"$HERE/../../standby-workloads.sh" up

STATE_CM=zipline-standby
if kubectl -n kube-system get configmap "$STATE_CM" >/dev/null 2>&1; then
  scraper=$(kubectl -n kube-system get configmap "$STATE_CM" -o jsonpath='{.data.scraper}')
  scrape_config=$(kubectl -n kube-system get configmap "$STATE_CM" -o jsonpath='{.data.scrape-config}')
  log_types=$(kubectl -n kube-system get configmap "$STATE_CM" -o jsonpath='{.data.log-types}')
  if [[ -n "$scraper" && "$scraper" != "None" && -n "$scrape_config" ]]; then
    aws amp update-scraper --region "$REGION" --scraper-id "$scraper" --scrape-configuration "configurationBlob=$scrape_config" >/dev/null
    echo "restored AMP scraper $scraper (metrics resume in about 2-3 minutes)"
  fi
  if [[ -n "$log_types" ]]; then
    logging=$(jq -cn --arg t "$log_types" '{clusterLogging: [{types: ($t | split(",")), enabled: true}]}')
    aws eks update-cluster-config --name "$CLUSTER" --region "$REGION" --logging "$logging" >/dev/null || true
    echo "turning control plane logs back on: $log_types"
  fi
  kubectl -n kube-system delete configmap "$STATE_CM" >/dev/null
fi

echo "waiting for the hub..."
if ! kubectl -n "$HUB_NAMESPACE" rollout status "deployment/$HUB_DEPLOYMENT" --timeout="${TIMEOUT_SECONDS}s"; then
  kubectl -n "$HUB_NAMESPACE" get pods -o wide >&2
  exit 1
fi
echo "hub ready after ${SECONDS}s"
