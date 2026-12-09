# ElastiCache IAM auth (aws.redis.auth = "iam"): the Hub and fetcher (orchestration role), Spark and Flink
# sign a connect token with their own role, so each needs elasticache:Connect on the cache and its user.
data "aws_iam_policy_document" "redis_iam_connect" {
  count = local.redis_iam ? 1 : 0

  statement {
    effect    = "Allow"
    actions   = ["elasticache:Connect"]
    resources = local.redis_iam_connect_resources
  }
}

resource "aws_iam_role_policy" "redis_iam_connect" {
  for_each = local.redis_iam ? {
    orchestration = aws_iam_role.orchestration_irsa.id
    spark         = aws_iam_role.spark_compute_execution.id
    flink         = aws_iam_role.flink_compute_execution.id
  } : {}

  name   = "${local.name_prefix}-${each.key}-redis-iam-connect"
  role   = each.value
  policy = data.aws_iam_policy_document.redis_iam_connect[0].json
}
