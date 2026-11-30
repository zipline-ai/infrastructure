"""DynamoDB import runs as the Spark role and sets retention on its log group."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


class DynamoDbImportLogsTest(unittest.TestCase):
    def test_spark_role_can_set_import_log_retention(self):
        source = (ROOT / "aws/zipline-orchestration/irsa.tf").read_text()
        policy = re.search(
            r'data "aws_iam_policy_document" "spark_compute_cloudwatch_logs_policy" \{.*?\n\}\n', source, re.S,
        ).group(0)
        statement = next(s for s in policy.split("statement {") if "logs:PutRetentionPolicy" in s)
        self.assertIn("log-group:/aws-dynamodb/imports", statement)
        self.assertNotIn('"*"', statement)


if __name__ == "__main__":
    unittest.main()
