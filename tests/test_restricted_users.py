"""Hub and Eval run Hadoop, which needs a UID that has a passwd entry in the image."""

from pathlib import Path
import subprocess
import unittest

import yaml

CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"


class RestrictedUsersTest(unittest.TestCase):
    def test_hub_and_eval_use_hubuser(self):
        values = {
            "global": {"customer_name": "test"},
            "database": {"host": "db.example.com"},
            "orchestration": {
                "hub": {"image": "ziplineai/hub", "verticleClass": "example.Hub"},
                "eval": {"image": "ziplineai/eval"},
            },
            "polaris": {"bootstrap": {"rbac": {"catalog": {"storage": {"type": "GCS"}}}}},
        }
        result = subprocess.run(
            ["helm", "template", "test", str(CHART), "-f", "-"],
            input=yaml.safe_dump(values), text=True, capture_output=True, check=True,
        )
        users = {
            doc["metadata"]["name"]: doc["spec"]["template"]["spec"]["containers"][0]["securityContext"]["runAsUser"]
            for doc in yaml.safe_load_all(result.stdout)
            if doc and doc["metadata"]["name"] in ("zipline-orchestration-hub", "zipline-eval")
            and doc["kind"] == "Deployment"
        }
        self.assertEqual(users, {"zipline-orchestration-hub": 999, "zipline-eval": 999})
