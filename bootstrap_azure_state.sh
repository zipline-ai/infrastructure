#!/usr/bin/env bash
set -euo pipefail

# Creates the storage that must exist before `tofu init` for an Azure environment:
# a resource group, an ADLS Gen2 storage account, and the artifact container. The
# artifact container also holds the Terraform state and the environment config, so
# it lives outside the environment's own resource group and survives `tofu destroy`.
# Safe to rerun. Writes azure/zipline-orchestration/backend.hcl (git-ignored).
#
# Usage: bootstrap_azure_state.sh <env>      e.g. bootstrap_azure_state.sh canary
#
# Override names with AZURE_LOCATION, AZURE_STATE_RESOURCE_GROUP,
# AZURE_STATE_STORAGE_ACCOUNT, and AZURE_STATE_CONTAINER.

if [ "$#" -ne 1 ]; then
  sed -n '3,13p' "$0" >&2
  exit 1
fi

env_name="$1"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
location="${AZURE_LOCATION:-westus}"
resource_group="${AZURE_STATE_RESOURCE_GROUP:-${env_name}-zipline-state-rg}"
# Storage account names are global, 3-24 lowercase letters and digits.
storage_account="${AZURE_STATE_STORAGE_ACCOUNT:-zipline${env_name//[^a-z0-9]/}az}"
container="${AZURE_STATE_CONTAINER:-zipline-${env_name}-artifacts}"
backend_file="${repo_root}/azure/zipline-orchestration/backend.hcl"

if ! [[ "${storage_account}" =~ ^[a-z0-9]{3,24}$ ]]; then
  echo "Storage account name '${storage_account}' must be 3-24 lowercase letters and digits; set AZURE_STATE_STORAGE_ACCOUNT." >&2
  exit 1
fi
# Container names: 3-63 chars of lowercase letters, digits and single hyphens, starting and
# ending with a letter or digit. Checked here because a bad name otherwise fails after the
# account exists, and the role-assignment retry loop reports it as an RBAC error.
if ! [[ "${container}" =~ ^[a-z0-9]([a-z0-9]|-[a-z0-9])+$ ]] || [ "${#container}" -lt 3 ] || [ "${#container}" -gt 63 ]; then
  echo "Container name '${container}' must be 3-63 lowercase letters, digits and single hyphens; set AZURE_STATE_CONTAINER." >&2
  exit 1
fi

az group create --name "${resource_group}" --location "${location}" --output none

az storage account create \
  --name "${storage_account}" \
  --resource-group "${resource_group}" \
  --location "${location}" \
  --sku Standard_LRS \
  --kind StorageV2 \
  --hns true \
  --min-tls-version TLS1_2 \
  --allow-blob-public-access false \
  --output none

# Blob versioning is unavailable with a hierarchical namespace. Soft delete recovers a
# deleted state file or container, but on HNS accounts it cannot recover an overwrite.
az storage account blob-service-properties update \
  --account-name "${storage_account}" \
  --resource-group "${resource_group}" \
  --enable-delete-retention true \
  --delete-retention-days 14 \
  --enable-container-delete-retention true \
  --container-delete-retention-days 14 \
  --output none

# The backend and the config scripts authenticate with Entra ID, not account keys.
account_id="$(az storage account show --name "${storage_account}" --resource-group "${resource_group}" --query id --output tsv)"
user_id="$(az ad signed-in-user show --query id --output tsv)"
if [ -z "$(az role assignment list --assignee "${user_id}" --scope "${account_id}" --role "Storage Blob Data Contributor" --query '[0].id' --output tsv)" ]; then
  az role assignment create \
    --assignee-object-id "${user_id}" \
    --assignee-principal-type User \
    --role "Storage Blob Data Contributor" \
    --scope "${account_id}" \
    --output none
fi

# A new role assignment can take a few minutes to reach the data plane.
for attempt in $(seq 1 20); do
  if az storage container create --name "${container}" --account-name "${storage_account}" --auth-mode login --output none 2>/dev/null; then
    break
  fi
  if [ "${attempt}" -eq 20 ]; then
    echo "Could not create container ${container}; check the Storage Blob Data Contributor assignment." >&2
    exit 1
  fi
  sleep 15
done

cat > "${backend_file}" <<HCL
resource_group_name  = "${resource_group}"
storage_account_name = "${storage_account}"
container_name       = "${container}"
key                  = "terraform/zipline-orchestration.tfstate"
use_azuread_auth     = true
HCL

cat <<MSG
Bootstrapped ${env_name}:
  resource group:  ${resource_group}
  storage account: ${storage_account}
  container:       ${container}  (artifacts, Terraform state, config)
Wrote ${backend_file}.

In the environment's tfvars, set:
  orchestration.deployment.artifact_prefix = "abfss://${container}@${storage_account}.dfs.core.windows.net/zipline/artifacts"
  azure.location                           = "${location}"
  azure.storage_account_name               = "${storage_account}"
  azure.storage_account_resource_group     = "${resource_group}"
  azure.artifact_container_managed         = false
MSG
