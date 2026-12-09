"""Plan the Azure root with mock providers to check storage naming, fixed-size node pools, and Event Hubs."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TF = os.environ.get("TERRAFORM", "terraform")
# Kept outside the root: OpenTofu loads every file in a root's tests/ on init and rejects
# override_during, which this test needs.
TEST = (Path(__file__).parent / "azure_storage_eventhubs.tftest.hcl").read_text()


class AzureStorageEventHubsTest(unittest.TestCase):
    def test_azure_root(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            for name in ("azure", "modules", "charts"):
                shutil.copytree(ROOT / name, path / name, ignore=shutil.ignore_patterns(".terraform*"))
            shutil.copy(ROOT / "images.json", path)
            root = path / "azure/zipline-orchestration"
            (root / "backend.tf").unlink()
            (root / "tests").mkdir(exist_ok=True)
            (root / "tests/storage_eventhubs.tftest.hcl").write_text(TEST)
            init = [TF, "init", "-backend=false", "-input=false", "-no-color"]
            cache = ROOT / "azure/zipline-orchestration/.terraform/providers"
            if cache.is_dir():
                init.append(f"-plugin-dir={cache}")
            result = subprocess.run(init, cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([TF, "test", "-no-color", "-filter=tests/storage_eventhubs.tftest.hcl"], cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
