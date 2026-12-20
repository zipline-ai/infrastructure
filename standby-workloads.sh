#!/usr/bin/env bash
# Shared by <cloud>/zipline-orchestration/crucible-{down,up}.sh.
#
# Usage: standby-workloads.sh down|up
# Uses the current kubectl context. down scales every Deployment and
# StatefulSet outside KEEP_NAMESPACES to 0 and suspends CronJobs and
# ScheduledSparkApplications, recording what it changed in the
# zipline.ai/standby-replicas annotation; up restores exactly that.
set -euo pipefail

KEEP_NAMESPACES="${KEEP_NAMESPACES:-kube-system}"
ANNOTATION="zipline.ai/standby-replicas"
JSONPATH_ANNOTATION="${ANNOTATION//./\\.}"

keep() { [[ " $KEEP_NAMESPACES " == *" $1 "* ]]; }

has_scheduled_spark() {
  kubectl api-resources -o name | grep -qx 'scheduledsparkapplications.sparkoperator.k8s.io'
}

suspendable_kinds() {
  echo cronjob
  has_scheduled_spark && echo scheduledsparkapplication
  return 0
}

down() {
  for kind in deployment statefulset; do
    kubectl get "$kind" -A -o jsonpath='{range .items[*]}{.metadata.namespace} {.metadata.name} {.spec.replicas}{"\n"}{end}' |
      while read -r ns name replicas; do
        keep "$ns" && continue
        [[ "$replicas" == "0" ]] && continue
        kubectl -n "$ns" annotate "$kind" "$name" --overwrite "$ANNOTATION=$replicas" >/dev/null
        kubectl -n "$ns" scale "$kind" "$name" --replicas=0 >/dev/null
        echo "scaled $kind $ns/$name from $replicas to 0"
      done
  done
  # Scheduled jobs would start nodes during standby.
  for kind in $(suspendable_kinds); do
    kubectl get "$kind" -A -o jsonpath='{range .items[*]}{.metadata.namespace} {.metadata.name} {.spec.suspend}{"\n"}{end}' |
      while read -r ns name suspended; do
        keep "$ns" && continue
        [[ "$suspended" == "true" ]] && continue
        kubectl -n "$ns" annotate "$kind" "$name" --overwrite "$ANNOTATION=resume" >/dev/null
        kubectl -n "$ns" patch "$kind" "$name" --type merge -p '{"spec":{"suspend":true}}' >/dev/null
        echo "suspended $kind $ns/$name"
      done
  done
}

up() {
  for kind in statefulset deployment; do
    kubectl get "$kind" -A -o jsonpath="{range .items[*]}{.metadata.namespace} {.metadata.name} {.metadata.annotations.$JSONPATH_ANNOTATION}{\"\n\"}{end}" |
      while read -r ns name replicas; do
        [[ -z "$replicas" ]] && continue
        kubectl -n "$ns" scale "$kind" "$name" --replicas="$replicas" >/dev/null
        kubectl -n "$ns" annotate "$kind" "$name" "$ANNOTATION-" >/dev/null
        echo "scaled $kind $ns/$name to $replicas"
      done
  done
  for kind in $(suspendable_kinds); do
    kubectl get "$kind" -A -o jsonpath="{range .items[*]}{.metadata.namespace} {.metadata.name} {.metadata.annotations.$JSONPATH_ANNOTATION}{\"\n\"}{end}" |
      while read -r ns name mark; do
        [[ "$mark" == "resume" ]] || continue
        kubectl -n "$ns" patch "$kind" "$name" --type merge -p '{"spec":{"suspend":false}}' >/dev/null
        kubectl -n "$ns" annotate "$kind" "$name" "$ANNOTATION-" >/dev/null
        echo "resumed $kind $ns/$name"
      done
  done
  has_scheduled_spark && run_now
}

# A daily schedule that was suspended has missed its runs, so start one now.
# The run is owned by its schedule, so deleting the schedule deletes it too.
# RUN_NOW_LOOKBACK_DAYS overrides --lookback-days for that one run only, to
# cover a standby longer than the schedule's own lookback.
RUN_NOW="${RUN_NOW:-cost-export}"
RUN_NOW_LOOKBACK_DAYS="${RUN_NOW_LOOKBACK_DAYS:-}"
run_now() {
  local name ns uid stamp
  for name in $RUN_NOW; do
    kubectl get scheduledsparkapplication -A --field-selector "metadata.name=$name" \
      -o jsonpath='{range .items[*]}{.metadata.namespace} {.metadata.uid}{"\n"}{end}' |
      while read -r ns uid; do
        kubectl -n "$ns" delete sparkapplication -l "zipline.ai/standby-run=$name" --ignore-not-found >/dev/null
        stamp=$(date -u +%Y%m%d%H%M%S)
        kubectl -n "$ns" get scheduledsparkapplication "$name" -o json |
          jq --arg run "$name-up-$stamp" --arg name "$name" --arg uid "$uid" --arg days "$RUN_NOW_LOOKBACK_DAYS" '
          def lookback: if $days == "" then . else
            (index("--lookback-days")) as $i
            | if $i == null then . + ["--lookback-days", $days] else .[$i + 1] = $days end end;
          {
            apiVersion: "sparkoperator.k8s.io/v1beta2",
            kind: "SparkApplication",
            metadata: {
              name: $run,
              labels: {"zipline.ai/standby-run": $name},
              ownerReferences: [{apiVersion: .apiVersion, kind: .kind, name: $name, uid: $uid}]
            },
            spec: (.spec.template | .arguments = ((.arguments // []) | lookback))
          }' | kubectl -n "$ns" create -f - >/dev/null
        echo "started sparkapplication $ns/$name-up-$stamp"
      done
  done
}

case "${1:-}" in
  down) down ;;
  up) up ;;
  *) echo "usage: $0 down|up" >&2; exit 2 ;;
esac
