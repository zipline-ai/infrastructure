#!/usr/bin/env bash
set -euo pipefail

# Downloads the canary orchestration config into a temp directory and diffs it
# against the git-ignored config files currently present locally.
# Usage: diff_canary_config.sh azure

cloud="${1:-}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${repo_root}/canary_config_common.sh"
current_root="${CANARY_CONFIG_ROOT:-${repo_root}/${cloud}/zipline-orchestration}"
tmp_root="$(mktemp -d)"
trap 'rm -rf "${tmp_root}"' EXIT

current_snapshot="${tmp_root}/current"
remote_snapshot="${tmp_root}/remote"
mkdir -p "${current_snapshot}" "${remote_snapshot}"

for f in "${required_files[@]}" "${optional_files[@]}"; do
  if [ -f "${current_root}/${f}" ]; then
    cp "${current_root}/${f}" "${current_snapshot}/"
  fi
done
CANARY_CONFIG_ROOT="${remote_snapshot}" "${repo_root}/pull_canary_config.sh" "${cloud}" >/dev/null

set +e
diff -ru "${current_snapshot}" "${remote_snapshot}"
status=$?
set -e

if [ "${status}" -eq 0 ]; then
  echo "No differences between local canary config and remote."
fi

exit "${status}"
