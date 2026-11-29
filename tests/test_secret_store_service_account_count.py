"""Check that unrelated apply-time provider values leave the account count known."""

import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TERRAFORM = os.environ.get("TERRAFORM", "terraform")


class SecretStoreServiceAccountCountTest(unittest.TestCase):
    def test_plan_with_unknown_secret_arn_and_no_dedicated_account(self):
        source = (ROOT / "modules/zipline-orchestration/main.tf").read_text()
        provider_secrets = re.search(r"^  provider_secrets\s*=.*$", source, re.MULTILINE)[0]
        account = source.split('resource "kubernetes_service_account_v1" "secret_store" {', 1)[1]
        count = re.search(r"^  count\s*=.*$", account, re.MULTILINE)[0]
        fixture = f"""
resource "terraform_data" "database" {{
  input = "database secret ARN"
}}

locals {{
  provider_context = {{
    secrets = {{
      database_remote_refs = {{
        username = {{ key = terraform_data.database.output }}
      }}
    }}
  }}
{provider_secrets}
}}

resource "terraform_data" "secret_store" {{
{count}
}}
"""
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "main.tf").write_text(fixture)
            subprocess.run(
                [TERRAFORM, "init", "-backend=false", "-no-color"],
                cwd=directory, check=True, capture_output=True,
            )
            result = subprocess.run(
                [TERRAFORM, "plan", "-no-color"], cwd=directory,
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Plan: 1 to add, 0 to change, 0 to destroy.", result.stdout)
