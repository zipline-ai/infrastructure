#!/usr/bin/env bash
set -euo pipefail

# Uploads the git-ignored canary orchestration config from
# <cloud>/zipline-orchestration/. Run diff_canary_config.sh first to see what changes.
# Usage: push_canary_config.sh azure

cloud="${1:-}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${repo_root}/canary_config_common.sh"
src="${CANARY_CONFIG_ROOT:-${repo_root}/${cloud}/zipline-orchestration}"

for f in "${required_files[@]}"; do
  [ -f "${src}/${f}" ] || { echo "Missing ${src}/${f}" >&2; exit 1; }
done
if [ -f "${src}/crucible.auto.tfvars.json" ]; then
  echo "${src} holds Crucible config; pull the canary config before pushing." >&2
  exit 1
fi

for f in "${required_files[@]}" "${optional_files[@]}"; do
  if [ -f "${src}/${f}" ]; then
    upload_config "${src}/${f}" "${f}"
  fi
done

echo "Pushed ${cloud} canary config to ${config_location}."
