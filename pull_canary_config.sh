#!/usr/bin/env bash
set -euo pipefail

# Downloads the git-ignored canary orchestration config (backend + tfvars, which
# can carry secrets) into <cloud>/zipline-orchestration/ for tofu. Removes any
# other environment's local config first, so Crucible and canary never mix.
# Usage: pull_canary_config.sh azure

cloud="${1:-}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${repo_root}/canary_config_common.sh"
dest="${CANARY_CONFIG_ROOT:-${repo_root}/${cloud}/zipline-orchestration}"

mkdir -p "${dest}"

# Download everything before touching local config, so a failed download leaves it intact.
stage="$(mktemp -d "${dest}/.pull.XXXXXX")"
trap 'rm -rf "${stage:-}"' EXIT

for f in "${required_files[@]}"; do
  download_config "${f}" "${stage}/${f}"
done
for f in "${optional_files[@]}"; do
  if blob_exists "${f}"; then
    download_config "${f}" "${stage}/${f}"
  fi
done

clean_ignored_config_files "${dest}"
find "${stage}" -mindepth 1 -maxdepth 1 -exec mv -t "${dest}" {} +
rmdir "${stage}"
trap - EXIT

echo "Pulled ${cloud} canary config from ${config_location} into ${dest} (git-ignored)."
