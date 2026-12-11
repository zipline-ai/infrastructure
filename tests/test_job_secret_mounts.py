"""Plan the AWS root with mock providers to check how the job Secrets are mounted on Spark and Flink pods."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TF = os.environ.get("TERRAFORM", "terraform")
TEST = (Path(__file__).parent / "job_secret_mounts.tftest.hcl").read_text()


class JobSecretMountsTest(unittest.TestCase):
    def test_aws_root(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            for name in ("aws", "modules", "charts"):
                shutil.copytree(ROOT / name, path / name, ignore=shutil.ignore_patterns(".terraform*"))
            shutil.copy(ROOT / "images.json", path)
            root = path / "aws/zipline-orchestration"
            (root / "backend.tf").unlink()
            (root / "tests").mkdir()
            (root / "tests/registry.tftest.hcl").write_text(TEST)
            init = [TF, "init", "-backend=false", "-input=false", "-no-color"]
            cache = ROOT / "aws/zipline-orchestration/.terraform/providers"
            if cache.is_dir():
                init.append(f"-plugin-dir={cache}")
            result = subprocess.run(init, cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([TF, "test", "-no-color"], cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
