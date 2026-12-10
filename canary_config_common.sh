# Shared settings for {pull,push,diff}_canary_config.sh. Sourced, not run.
# Expects $cloud to be set by the caller.
#
# The Azure canary keeps its config next to its Terraform state, in the artifact
# container created by bootstrap_azure_state.sh. AWS and GCP canaries live in the
# infra-aws-prod and infra-gcp-prod repositories.

case "${cloud}" in
  azure)
    storage_account="${CANARY_CONFIG_STORAGE_ACCOUNT:-ziplinecanaryaz}"
    container="${CANARY_CONFIG_CONTAINER:-zipline-canary-artifacts}"
    prefix="${CANARY_CONFIG_PREFIX:-config/zipline-orchestration}"
    config_location="${storage_account}/${container}/${prefix}"
    # backend.hcl and the tfvars are required; the rest are pushed when present.
    required_files=(backend.hcl canary.auto.tfvars.json)
    optional_files=(.terraform.lock.hcl dns-provider.tf dns.auto.tfvars.json)
    ;;
  *)
    echo "Usage: $0 azure" >&2
    exit 1
    ;;
esac

# Exits on a failed lookup: treating it as "absent" would skip the file and report success.
blob_exists() {
  local result
  result="$(az storage blob exists --account-name "${storage_account}" --container-name "${container}" \
    --name "${prefix}/$1" --auth-mode login --query exists --output tsv)" || result=""
  case "${result}" in
    true) return 0 ;;
    false) return 1 ;;
    *)
      echo "Could not check whether ${config_location}/$1 exists." >&2
      exit 1
      ;;
  esac
}

download_config() {
  az storage blob download --account-name "${storage_account}" --container-name "${container}" \
    --name "${prefix}/$1" --file "$2" --auth-mode login --overwrite true --no-progress --output none
}

upload_config() {
  az storage blob upload --account-name "${storage_account}" --container-name "${container}" \
    --name "${prefix}/$2" --file "$1" --auth-mode login --overwrite true --no-progress --output none
}

clean_ignored_config_files() {
  find "$1" -mindepth 1 -maxdepth 1 \( \
    -name 'backend.hcl' -o \
    -name '.terraform.lock.hcl' -o \
    -name '.terraform' -o \
    -name '*.tfvars' -o \
    -name '*.tfvars.json' -o \
    -name '*.auto.tfvars' -o \
    -name '*.auto.tfvars.json' -o \
    -name 'current-helm-values.*' -o \
    -name 'dns-provider.tf' -o \
    -name 'cloudflare.tf' -o \
    -name 'github.tf' -o \
    -name 'ci-access.tf' -o \
    -name 'demo-generator.tf' -o \
    -name 'schema-registry.tf' -o \
    -name '.crucible-config' -o \
    -name 'crucible-config' \
  \) -exec rm -rf {} +
}
