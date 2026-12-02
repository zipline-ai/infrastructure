# Shared settings for {pull,push,diff}_simple_config.sh. Sourced, not run.
# Expects $cloud to be set by the caller.

case "${cloud}" in
  aws)
    config_uri="s3://${SIMPLE_CONFIG_BUCKET:-zipline-simple-opentofu-state}/${SIMPLE_CONFIG_PREFIX:-config}"
    config_files=(backend.hcl simple.auto.tfvars .terraform.lock.hcl)
    ;;
  *)
    echo "Usage: $0 [aws]" >&2
    exit 1
    ;;
esac

profile="${SIMPLE_PROFILE:-}"

copy_config() {
  if [ -n "${profile:-}" ]; then
    aws --profile "${profile}" s3 cp "$1" "$2"
  else
    aws s3 cp "$1" "$2"
  fi
}
