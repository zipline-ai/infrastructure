"""Render the chart with Helm: python3 -m unittest discover -s tests."""

from pathlib import Path
import re
import subprocess
import unittest


CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"

# Hooks helm runs after install, and the job each one belongs to. The Polaris
# bootstrap is the one with a downstream dependency: it mints the credential Hub
# resolves {OC_CREDENTIAL} from, so nothing cosmetic should be able to abort the
# release before it runs.
POLARIS_BOOTSTRAP = "polaris-bootstrap"
SET_HUB_BASE_URL = "set-hub-base-url"


def render():
    command = [
        "helm", "template", "test", str(CHART),
        "--set", "global.customer_name=test",
        "--set", "database.host=postgres",
        "--set", "polaris.bootstrap.rbac.catalog.storage.type=S3",
        "--set", "orchestration.hub.image=test/hub",
        "--set", "orchestration.hub.verticleClass=test.Hub",
        "--set", "orchestration.eval.image=test/eval",
        # set-hub-base-url only renders when the hub has no host of its own,
        # which is the infratest shape rather than the crucible one.
        "--set", "ingress.hub.host=",
    ]
    result = subprocess.run(command, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    return result.stdout


def hook_weights(rendered):
    """Map job name -> post-install hook weight, for every Job in the release."""
    weights = {}
    for doc in rendered.split("\n---\n"):
        if "kind: Job" not in doc:
            continue
        name = re.search(r"^  name: (\S+)", doc, re.M)
        hook = re.search(r'"helm\.sh/hook":\s*(\S+)', doc)
        if not name or not hook or "post-install" not in hook.group(1):
            continue
        weight = re.search(r'"helm\.sh/hook-weight":\s*"?(-?\d+)"?', doc)
        weights[name.group(1)] = int(weight.group(1)) if weight else 0
    return weights


class PostInstallHookOrderTest(unittest.TestCase):
    def test_set_hub_base_url_runs_after_the_polaris_bootstrap(self):
        weights = hook_weights(render())
        self.assertIn(SET_HUB_BASE_URL, weights, f"job not rendered; got {sorted(weights)}")
        self.assertIn(POLARIS_BOOTSTRAP, weights, f"job not rendered; got {sorted(weights)}")
        self.assertGreater(
            weights[SET_HUB_BASE_URL],
            weights[POLARIS_BOOTSTRAP],
            "set-hub-base-url must not gate the Polaris bootstrap: a failure there "
            "aborts the release before Hub's catalog credential exists",
        )

    def test_every_post_install_job_declares_a_weight(self):
        # An omitted weight silently means 0, which is what put a cosmetic job
        # ahead of the bootstrap in the first place.
        weights = render()
        missing = [
            name for name, weight in hook_weights(weights).items()
            if f'"helm.sh/hook-weight"' not in _doc_for(weights, name)
        ]
        self.assertEqual(missing, [], f"post-install jobs without an explicit hook-weight: {missing}")


def _doc_for(rendered, job_name):
    for doc in rendered.split("\n---\n"):
        if "kind: Job" in doc and re.search(rf"^  name: {re.escape(job_name)}$", doc, re.M):
            return doc
    return ""


if __name__ == "__main__":
    unittest.main()
