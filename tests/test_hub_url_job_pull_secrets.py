"""The set-hub-base-url hook pulls its image without the Zipline pull secret.

That secret is a Docker Hub token scoped to ziplineai/*, so sending it for
docker.io/alpine/k8s fails with 401 and Helm times out on the hook. Private
registries get pull access at the cluster level, as for the other non-Zipline images.
"""

from pathlib import Path
import subprocess
import unittest

import yaml

CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"


class HubUrlJobPullSecretsTest(unittest.TestCase):
    def test_hook_does_not_send_the_zipline_pull_secret(self):
        values = {
            "global": {"customer_name": "test"},
            "database": {"host": "postgres"},
            "polaris": {"bootstrap": {"rbac": {"catalog": {"storage": {"type": "S3"}}}}},
            "orchestration": {
                "hub": {"image": "test/hub", "verticleClass": "test.Hub"},
                "eval": {"image": "test/eval"},
            },
        }
        result = subprocess.run(
            ["helm", "template", "test", str(CHART), "--namespace", "zipline-system", "-f", "-"],
            input=yaml.safe_dump(values), text=True, capture_output=True,
        )
        if result.returncode:
            raise AssertionError(result.stderr)
        job = next(
            doc for doc in yaml.safe_load_all(result.stdout)
            if doc and doc["kind"] == "Job" and doc["metadata"]["name"] == "set-hub-base-url"
        )
        self.assertNotIn("imagePullSecrets", job["spec"]["template"]["spec"])


if __name__ == "__main__":
    unittest.main()
