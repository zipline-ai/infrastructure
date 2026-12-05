# Spark and Flink jobs read the Polaris engine credential from here through
# OC_CREDENTIAL_VAULT_URI, with their own IRSA roles, so the Hub never fills it into
# job specs and a rotated credential reaches running jobs. The chart's PushSecret keeps
# it in sync with the in-cluster Secret the Polaris bootstrap owns.
resource "aws_secretsmanager_secret" "polaris_engine_credential" {
  name                    = "${local.name_prefix}-polaris-engine-credential"
  description             = "Polaris engine client credential (client_id:client_secret), pushed from the cluster by External Secrets"
  kms_key_id              = local.cloud_args.encryption_kms_key_arn != "" ? local.cloud_args.encryption_kms_key_arn : null
  recovery_window_in_days = local.cloud_args.secret_force_delete ? 0 : 30

  # External Secrets refuses to overwrite a secret without this tag.
  tags = {
    "managed-by" = "external-secrets"
  }
}

locals {
  polaris_engine_kms_condition = {
    "kms:ViaService"                  = "secretsmanager.${local.cloud_args.region}.amazonaws.com"
    "kms:EncryptionContext:SecretARN" = aws_secretsmanager_secret.polaris_engine_credential.arn
  }
}

data "aws_iam_policy_document" "polaris_engine_credential_read" {
  statement {
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [aws_secretsmanager_secret.polaris_engine_credential.arn]
  }

  dynamic "statement" {
    for_each = local.cloud_args.encryption_kms_key_arn != "" ? [1] : []
    content {
      effect    = "Allow"
      actions   = ["kms:Decrypt"]
      resources = [local.cloud_args.encryption_kms_key_arn]
      dynamic "condition" {
        for_each = local.polaris_engine_kms_condition
        content {
          test     = "StringEquals"
          variable = condition.key
          values   = [condition.value]
        }
      }
    }
  }
}

data "aws_iam_policy_document" "polaris_engine_credential_push" {
  source_policy_documents = [data.aws_iam_policy_document.polaris_engine_credential_read.json]

  # External Secrets also syncs the secret's resource policy; with none configured it deletes any.
  statement {
    effect = "Allow"
    actions = [
      "secretsmanager:PutSecretValue",
      "secretsmanager:GetResourcePolicy",
      "secretsmanager:DeleteResourcePolicy",
    ]
    resources = [aws_secretsmanager_secret.polaris_engine_credential.arn]
  }

  dynamic "statement" {
    for_each = local.cloud_args.encryption_kms_key_arn != "" ? [1] : []
    content {
      effect    = "Allow"
      actions   = ["kms:GenerateDataKey"]
      resources = [local.cloud_args.encryption_kms_key_arn]
      dynamic "condition" {
        for_each = local.polaris_engine_kms_condition
        content {
          test     = "StringEquals"
          variable = condition.key
          values   = [condition.value]
        }
      }
    }
  }
}

# External Secrets authenticates as the orchestration service account.
resource "aws_iam_role_policy" "orchestration_polaris_engine_credential" {
  name   = "${local.name_prefix}-orchestration-polaris-engine-credential"
  role   = aws_iam_role.orchestration_irsa.id
  policy = data.aws_iam_policy_document.polaris_engine_credential_push.json
}

resource "aws_iam_role_policy" "spark_compute_polaris_engine_credential" {
  name   = "${local.name_prefix}-spark-polaris-engine-credential"
  role   = aws_iam_role.spark_compute_execution.id
  policy = data.aws_iam_policy_document.polaris_engine_credential_read.json
}

resource "aws_iam_role_policy" "flink_compute_polaris_engine_credential" {
  name   = "${local.name_prefix}-flink-polaris-engine-credential"
  role   = aws_iam_role.flink_compute_execution.id
  policy = data.aws_iam_policy_document.polaris_engine_credential_read.json
}
