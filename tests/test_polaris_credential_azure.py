"""Plan the AWS root with mock providers to check how the Polaris engine credential reaches jobs, on Azure."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TF = os.environ.get("TERRAFORM", "terraform")


class PolarisCredentialAzureTest(unittest.TestCase):
    def test_azure_root(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            for name in ("azure", "modules", "charts"):
                shutil.copytree(ROOT / name, path / name, ignore=shutil.ignore_patterns(".terraform*"))
            shutil.copy(ROOT / "images.json", path)
            root = path / "azure/zipline-orchestration"
            (root / "backend.tf").unlink()
            init = [TF, "init", "-backend=false", "-input=false", "-no-color"]
            cache = ROOT / "azure/zipline-orchestration/.terraform/providers"
            if cache.is_dir():
                init.append(f"-plugin-dir={cache}")
            result = subprocess.run(init, cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([TF, "test", "-no-color", "-filter=tests/polaris_credential.tftest.hcl"], cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
