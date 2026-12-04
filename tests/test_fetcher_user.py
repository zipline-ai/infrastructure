"""Render the chart with Helm: python3 -m unittest discover -s tests."""

from pathlib import Path
import subprocess
import unittest

import yaml


CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"


def fetcher_container():
    rendered = subprocess.run([
        "helm", "template", "test", str(CHART),
        "--set", "global.customer_name=test",
        "--set", "database.host=postgres",
        "--set", "polaris.bootstrap.rbac.catalog.storage.type=S3",
        "--set", "orchestration.hub.image=test/hub",
        "--set", "orchestration.hub.verticleClass=test.Hub",
        "--set", "orchestration.eval.image=test/eval",
        "--set", "global.deploy_fetcher=true",
        "--set", "orchestration.fetcher.image=test/fetcher",
    ], capture_output=True, text=True, check=True).stdout
    for doc in yaml.safe_load_all(rendered):
        if doc and doc.get("kind") == "Deployment" and doc["metadata"]["name"] == "zipline-fetcher":
            return doc["spec"]["template"]["spec"]["containers"][0]
    raise AssertionError("zipline-fetcher not rendered")


class FetcherUserTest(unittest.TestCase):
    # A uid with no /etc/passwd entry fails Hadoop's login ("invalid null input: name"), which
    # breaks every dynamic aggregate fetch.
    def test_fetcher_runs_as_a_named_user(self):
        self.assertEqual(fetcher_container()["securityContext"]["runAsUser"], 65534)


if __name__ == "__main__":
    unittest.main()
