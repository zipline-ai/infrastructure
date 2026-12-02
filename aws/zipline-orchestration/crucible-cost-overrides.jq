# Apply only to the Crucible AWS canary, including when a custom config bucket
# is supplied to pull_crucible_config.sh. Keep shared Terraform defaults intact.
if .orchestration.deployment.customer_name == "crucible"
   and .orchestration.ingress.domain == "crucible-aws.zipline.ai" then
  .aws.eks_instance_type = "m5a.large"
  | .orchestration.extra_values = (
      (.orchestration.extra_values // [])
      | if any(.[]; .compute.warmPool? != null) then
          map(if .compute.warmPool? != null then
                .compute.warmPool.enabled = false
              else . end)
        else
          . + [{compute: {warmPool: {enabled: false}}}]
        end
    )
else
  .
end
