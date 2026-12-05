"""Render the chart with Helm: python3 -m unittest discover -s tests."""

from pathlib import Path
import subprocess
import unittest

import yaml


CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"
INGRESSES = {
    "orchestration-hub-ingress",
    "orchestration-ui-ingress",
    "orchestration-spark-history-ingress",
    "eval-ingress",
    "fetcher-ingress",
}


def render():
    return subprocess.run([
        "helm", "template", "test", str(CHART),
        "--set", "global.customer_name=test",
        "--set", "database.host=postgres",
        "--set", "polaris.bootstrap.rbac.catalog.storage.type=S3",
        "--set", "orchestration.hub.image=test/hub",
        "--set", "orchestration.hub.verticleClass=test.Hub",
        "--set", "orchestration.eval.image=test/eval",
        "--set", "orchestration.fetcher.image=test/fetcher",
        "--set", "global.deploy_fetcher=true",
    ], capture_output=True, text=True, check=True).stdout


class DomainlessIngressHostTest(unittest.TestCase):
    # nginx serves a request from the server block of its Host; once some ingresses carry the
    # load balancer's hostname (AWS), a route without it falls through to the UI. Host-less
    # everywhere, as on GCP where an IP host is rejected, keeps every route in one block.
    def test_job_sets_no_ingress_host_and_clears_old_ones(self):
        rendered = render()
        self.assertNotIn('"op":"add","path":"/spec/rules/0/host"', rendered)
        self.assertNotIn('\\"op\\":\\"replace\\",\\"path\\":\\"/spec/rules/0/host', rendered)
        self.assertIn('[{"op":"remove","path":"/spec/rules/0/host"}]', rendered)
        loop = next(line for line in rendered.splitlines() if line.strip().startswith("for ingress in"))
        self.assertEqual(set(loop.split(" in ", 1)[1].rstrip("; do").split()), INGRESSES)

    def test_job_may_patch_every_ingress_it_clears(self):
        names = {
            name
            for doc in yaml.safe_load_all(render())
            if doc and doc.get("kind") == "Role"
            for rule in doc.get("rules", [])
            if "ingresses" in rule.get("resources", [])
            for name in rule.get("resourceNames", [])
        }
        self.assertLessEqual(INGRESSES, names)


if __name__ == "__main__":
    unittest.main()
