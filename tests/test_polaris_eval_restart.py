"""Render the chart with Helm: python3 -m unittest discover -s tests."""

from pathlib import Path
import subprocess
import unittest

import yaml


CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"


def render():
    result = subprocess.run([
        "helm", "template", "test", str(CHART),
        "--set", "global.customer_name=test",
        "--set", "database.host=postgres",
        "--set", "polaris.bootstrap.rbac.catalog.storage.type=S3",
        "--set", "orchestration.hub.image=test/hub",
        "--set", "orchestration.hub.verticleClass=test.Hub",
        "--set", "orchestration.eval.image=test/eval",
    ], capture_output=True, text=True, check=True)
    return result.stdout


class PolarisEvalRestartTest(unittest.TestCase):
    # Eval reads OC_CREDENTIAL only at startup; without a restart it keeps the pre-bootstrap value
    # and every Polaris schema read (dynamic sources) is rejected.
    def test_bootstrap_restarts_eval_after_writing_the_credential(self):
        rendered = render()
        script = rendered[rendered.index("def restart_credential_consumers"):]
        self.assertIn('restart_deployment("zipline-orchestration-hub")', script)
        self.assertIn('restart_deployment("zipline-eval", ok=(200, 404))', script)
        call = rendered.rindex("restart_credential_consumers()")
        self.assertIn("write_kubernetes_secret(", rendered[call - 400:call])

    def test_bootstrap_may_patch_the_eval_deployment(self):
        roles = [d for d in yaml.safe_load_all(render()) if d and d.get("kind") == "Role"]
        names = {
            name
            for role in roles
            for rule in role.get("rules", [])
            if "deployments" in rule.get("resources", [])
            for name in rule.get("resourceNames", [])
        }
        self.assertIn("zipline-eval", names)
        self.assertIn("zipline-orchestration-hub", names)


if __name__ == "__main__":
    unittest.main()
