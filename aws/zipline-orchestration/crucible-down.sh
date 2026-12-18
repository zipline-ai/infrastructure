#!/usr/bin/env bash
# Put an AWS Zipline stack into standby: scale every workload outside
# kube-system to 0 so Karpenter removes its nodes. The EKS control plane, the
# managed node group (Karpenter and the AWS controllers), RDS, DynamoDB and S3
# stay, so crucible-up.sh brings the stack back in minutes.
#
# Usage: crucible-down.sh [cluster-name] [region]
# A later `tofu apply` that re-renders a helm release resets its replicas.
# While in standby the external-secrets and cert-manager webhooks are down, so
# any `tofu apply` that changes their resources fails; run crucible-up.sh first.
set -euo pipefail

CLUSTER="${1:-crucible-eks}"
REGION="${2:-us-west-2}"
HERE="$(cd "$(dirname "$0")" && pwd)"

export KUBECONFIG="${KUBECONFIG:-$(mktemp)}"
aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" --kubeconfig "$KUBECONFIG" >/dev/null

"$HERE/../../standby-workloads.sh" down

# Observability that keeps billing with no workloads. The originals are saved
# in kube-system/zipline-standby; crucible-up.sh restores them.
STATE_CM=zipline-standby
if ! kubectl -n kube-system get configmap "$STATE_CM" >/dev/null 2>&1; then
  cluster_arn=$(aws eks describe-cluster --name "$CLUSTER" --region "$REGION" --query cluster.arn --output text)
  scraper=$(aws amp list-scrapers --region "$REGION" --query "scrapers[?source.eksConfiguration.clusterArn=='$cluster_arn'].scraperId | [0]" --output text)
  scrape_config=""
  if [[ "$scraper" != "None" ]]; then
    scrape_config=$(aws amp describe-scraper --region "$REGION" --scraper-id "$scraper" --query scraper.scrapeConfiguration.configurationBlob --output text)
  fi
  log_types=$(aws eks describe-cluster --name "$CLUSTER" --region "$REGION" --query 'cluster.logging.clusterLogging[?enabled].types[]' --output text | tr '\t' ',')
  kubectl -n kube-system create configmap "$STATE_CM" \
    --from-literal=scraper="$scraper" --from-literal=scrape-config="$scrape_config" --from-literal=log-types="$log_types" >/dev/null
fi
scraper=$(kubectl -n kube-system get configmap "$STATE_CM" -o jsonpath='{.data.scraper}')
log_types=$(kubectl -n kube-system get configmap "$STATE_CM" -o jsonpath='{.data.log-types}')
if [[ -n "$scraper" && "$scraper" != "None" ]]; then
  # Matches no targets, so the scraper ingests nothing.
  idle_config=$(printf '%s\n' 'global:' '  scrape_interval: 5m' 'scrape_configs:' '  - job_name: standby' \
    '    kubernetes_sd_configs:' '      - role: node' '    relabel_configs:' '      - action: drop' \
    '        regex: .*' '        source_labels: [__name__]' | base64 -w0)
  aws amp update-scraper --region "$REGION" --scraper-id "$scraper" --scrape-configuration "configurationBlob=$idle_config" >/dev/null
  echo "paused AMP scraper $scraper"
fi
if [[ -n "$log_types" ]]; then
  logging=$(jq -cn --arg t "$log_types" '{clusterLogging: [{types: ($t | split(",")), enabled: false}]}')
  # Fails if the cluster already has logging off or another update running; standby still works.
  aws eks update-cluster-config --name "$CLUSTER" --region "$REGION" --logging "$logging" >/dev/null || true
  echo "turning off control plane logs: $log_types"
fi

echo "waiting for Karpenter to remove its nodes..."
deadline=$((SECONDS + 900))
while (( SECONDS < deadline )); do
  left=$(kubectl get nodeclaims.karpenter.sh --no-headers 2>/dev/null | wc -l)
  (( left == 0 )) && { echo "standby: no Karpenter nodes left after ${SECONDS}s"; exit 0; }
  sleep 15
done
echo "Karpenter nodes still present after 15 minutes:" >&2
kubectl get nodeclaims.karpenter.sh >&2
exit 1
