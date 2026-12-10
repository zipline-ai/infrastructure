#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat >&2 <<EOF
Usage: $0 <aws|azure|gcp>

Uploads Crucible orchestration config for the selected cloud from the
git-ignored local files used by that cloud's Terraform wrapper.
EOF
}

require_file() {
  if [ ! -f "$1" ]; then
    echo "Missing $1" >&2
    exit 1
  fi
}

require_grouped_tfvars() {
  local cloud="$1"
  local file="$2"

  require_file "${file}"

  if ! command -v jq >/dev/null 2>&1; then
    echo "jq is required to validate Crucible tfvars." >&2
    exit 1
  fi

  if ! jq -e --arg cloud "${cloud}" 'has("orchestration") and has($cloud)' "${file}" >/dev/null; then
    echo "${file} must contain top-level orchestration and ${cloud} objects. Run pull_crucible_config.sh ${cloud} first." >&2
    exit 1
  fi
}

upload_optional_s3_object() {
  local bucket="$1"
  local prefix="$2"
  local file="$3"
  local name="$4"
  local key="${prefix:+${prefix}/}${name}"

  if [ -f "${file}" ]; then
    aws s3 cp "${file}" "s3://${bucket}/${key}"
  fi
}

upload_optional_gcs_object() {
  local bucket="$1"
  local prefix="$2"
  local file="$3"
  local name="$4"
  local key="${prefix:+${prefix}/}${name}"

  if [ -f "${file}" ]; then
    gcloud storage cp "${file}" "gs://${bucket}/${key}" --quiet
  fi
}

upload_optional_azure_blob() {
  local storage_account="$1"
  local container="$2"
  local name="$3"
  local file="$4"

  if [ -f "${file}" ]; then
    az storage blob upload \
      --account-name "${storage_account}" \
      --container-name "${container}" \
      --name "${name}" \
      --file "${file}" \
      --auth-mode login \
      --overwrite true \
      --output none
  fi
}

if [ "$#" -ne 1 ]; then
  usage
  exit 1
fi

cloud="$1"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "${cloud}" in
  aws)
    bucket="${CRUCIBLE_CONFIG_BUCKET:-zipline-crucible-vars}"
    wrapper_key="${CRUCIBLE_CONFIG_KEY:-zipline-orchestration/crucible.auto.tfvars.json}"
    config_prefix="${wrapper_key%/*}"
    if [ "${config_prefix}" = "${wrapper_key}" ]; then
      config_prefix=""
    fi
    backend_key="${config_prefix:+${config_prefix}/}backend.hcl"
    wrapper_root="${CRUCIBLE_CONFIG_ROOT:-${repo_root}/aws/zipline-orchestration}"
    backend_file="${wrapper_root}/backend.hcl"
    wrapper_file="${wrapper_root}/crucible.auto.tfvars.json"

    require_file "${backend_file}"
    require_grouped_tfvars aws "${wrapper_file}"

    aws s3 cp "${backend_file}" "s3://${bucket}/${backend_key}"
    aws s3 cp "${wrapper_file}" "s3://${bucket}/${wrapper_key}"
    upload_optional_s3_object "${bucket}" "${config_prefix}" "${wrapper_root}/dns-provider.tf" "dns-provider.tf"
    upload_optional_s3_object "${bucket}" "${config_prefix}" "${wrapper_root}/dns.auto.tfvars.json" "dns.auto.tfvars.json"
    upload_optional_s3_object "${bucket}" "${config_prefix}" "${wrapper_root}/.terraform.lock.hcl" ".terraform.lock.hcl"
    ;;
  azure)
    storage_account="${AZURE_CONFIG_STORAGE_ACCOUNT:-ziplinecanaryaz}"
    container="${AZURE_CONFIG_CONTAINER:-zipline-canary-artifacts}"
    prefix="${AZURE_CONFIG_PREFIX:-crucible-azure/zipline-orchestration}"
    src="${CRUCIBLE_CONFIG_DIR:-${repo_root}/azure/zipline-orchestration}"

    require_file "${src}/backend.hcl"
    require_grouped_tfvars azure "${src}/crucible.auto.tfvars.json"

    az storage blob upload \
      --account-name "${storage_account}" \
      --container-name "${container}" \
      --name "${prefix}/backend.hcl" \
      --file "${src}/backend.hcl" \
      --auth-mode login \
      --overwrite true \
      --output none

    az storage blob upload \
      --account-name "${storage_account}" \
      --container-name "${container}" \
      --name "${prefix}/crucible.auto.tfvars.json" \
      --file "${src}/crucible.auto.tfvars.json" \
      --auth-mode login \
      --overwrite true \
      --output none

    # Environment-specific overlays (CI access, demo generators, schema registry, GitHub variables) live
    # only in the config store, next to the tfvars they belong to.
    for overlay in dns-provider.tf ci-access.tf demo-generator.tf schema-registry.tf github.tf; do
      upload_optional_azure_blob "${storage_account}" "${container}" "${prefix}/${overlay}" "${src}/${overlay}"
    done
    upload_optional_azure_blob "${storage_account}" "${container}" "${prefix}/dns.auto.tfvars.json" "${src}/dns.auto.tfvars.json"
    upload_optional_azure_blob "${storage_account}" "${container}" "${prefix}/.terraform.lock.hcl" "${src}/.terraform.lock.hcl"
    ;;
  gcp)
    bucket="${CRUCIBLE_CONFIG_BUCKET:-zipline-crucible-vars}"
    wrapper_key="${CRUCIBLE_CONFIG_KEY:-gcp/zipline-orchestration/crucible.auto.tfvars.json}"
    config_prefix="${wrapper_key%/*}"
    if [ "${config_prefix}" = "${wrapper_key}" ]; then
      config_prefix=""
    fi
    backend_key="${config_prefix:+${config_prefix}/}backend.hcl"
    wrapper_root="${CRUCIBLE_CONFIG_ROOT:-${repo_root}/gcp/zipline-orchestration}"
    backend_file="${wrapper_root}/backend.hcl"
    wrapper_file="${wrapper_root}/crucible.auto.tfvars.json"

    require_file "${backend_file}"
    require_grouped_tfvars gcp "${wrapper_file}"

    gcloud storage cp "${backend_file}" "gs://${bucket}/${backend_key}" --quiet
    gcloud storage cp "${wrapper_file}" "gs://${bucket}/${wrapper_key}" --quiet
    upload_optional_gcs_object "${bucket}" "${config_prefix}" "${wrapper_root}/dns-provider.tf" "dns-provider.tf"
    upload_optional_gcs_object "${bucket}" "${config_prefix}" "${wrapper_root}/dns.auto.tfvars.json" "dns.auto.tfvars.json"
    upload_optional_gcs_object "${bucket}" "${config_prefix}" "${wrapper_root}/.terraform.lock.hcl" ".terraform.lock.hcl"
    ;;
  *)
    usage
    exit 1
    ;;
esac