# Test-only: reproduces a customer hub that defaults to EMR Serverless (from infra-aws-prod
# base-aws/emr.tf + orchestration-aws/irsa.tf) on top of this Crucible stack.

resource "aws_cloudwatch_log_group" "emr_logs" {
  name              = "/emr/zipline-${local.name_prefix}"
  retention_in_days = 7
}

data "aws_iam_policy_document" "emr_serverless_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["emr-serverless.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "emr_serverless_role" {
  name               = "zipline_${local.name_prefix}_emr_serverless_role"
  assume_role_policy = data.aws_iam_policy_document.emr_serverless_assume_role.json
}

data "aws_iam_policy_document" "emr_job" {
  statement {
    effect = "Allow"
    actions = [
      "logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogGroups", "logs:DescribeLogStreams",
      "dynamodb:*", "glue:Get*", "glue:BatchGet*", "glue:CreateTable", "glue:UpdateTable", "glue:CreatePartition",
      "glue:BatchCreatePartition", "glue:UpdatePartition", "glue:DeleteTable", "glue:CreateDatabase",
      "s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:ListBucket",
    ]
    resources = ["*"]
  }
  statement {
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    # The hub forwards its vault refs (incl. the Polaris engine credential) to every job.
    resources = concat([for s in data.aws_secretsmanager_secret.databricks : s.arn], ["arn:aws:secretsmanager:us-west-2:469511672851:secret:${local.name_prefix}-polaris-engine-credential-*"])
  }
}

resource "aws_iam_role_policy" "emr_job" {
  name   = "zipline_${local.name_prefix}_emr_serverless_policy"
  role   = aws_iam_role.emr_serverless_role.id
  policy = data.aws_iam_policy_document.emr_job.json
}

resource "aws_security_group" "emr" {
  name   = "${local.name_prefix}-emr-sg"
  vpc_id = aws_security_group.zipline.vpc_id
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_emrserverless_application" "spark" {
  name          = "zipline-emr-${local.name_prefix}"
  type          = "Spark"
  release_label = "emr-7.12.0"
  auto_start_configuration {
    enabled = true
  }
  auto_stop_configuration {
    enabled              = true
    idle_timeout_minutes = 15
  }
  network_configuration {
    subnet_ids         = [local.resolved_primary_subnet_id]
    security_group_ids = [aws_security_group.emr.id]
  }
}

# Hub: submit, track and cancel EMR jobs, and pass the job role.
data "aws_iam_policy_document" "orchestration_emr" {
  statement {
    effect = "Allow"
    actions = [
      "emr-serverless:StartJobRun", "emr-serverless:GetJobRun", "emr-serverless:CancelJobRun",
      "emr-serverless:ListJobRuns", "emr-serverless:ListApplications", "emr-serverless:GetApplication",
      "emr-serverless:GetDashboardForJobRun", "emr-serverless:TagResource", "elasticmapreduce:ListStudios",
      "ec2:DescribeSubnets", "ec2:DescribeSecurityGroups",
    ]
    resources = ["*"]
  }
  statement {
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.emr_serverless_role.arn]
  }
}

resource "aws_iam_role_policy" "orchestration_emr" {
  name   = "${local.name_prefix}-orchestration-emr"
  role   = aws_iam_role.orchestration_irsa.id
  policy = data.aws_iam_policy_document.orchestration_emr.json
}

output "emr_execution_role_arn" {
  value = aws_iam_role.emr_serverless_role.arn
}

output "emr_log_group" {
  value = aws_cloudwatch_log_group.emr_logs.name
}
