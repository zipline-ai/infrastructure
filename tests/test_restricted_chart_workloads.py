"""Render the chart with Helm: python3 -m unittest discover -s tests."""

from pathlib import Path
import subprocess
import unittest

import yaml


CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"


def render():
    return [d for d in yaml.safe_load_all(subprocess.run([
        "helm", "template", "test", str(CHART), "--namespace", "zipline-system",
        "--set", "global.customer_name=test",
        "--set", "global.artifact_prefix=s3://test/artifacts",
        "--set", "global.deploy_fetcher=true",
        "--set", "database.host=postgres",
        "--set", "polaris.bootstrap.rbac.catalog.storage.type=S3",
        "--set", "orchestration.hub.image=test/hub",
        "--set", "orchestration.hub.verticleClass=test.Hub",
        "--set", "orchestration.eval.image=test/eval",
        "--set", "orchestration.fetcher.image=test/fetcher",
        "--set", "costExport.enabled=true",
        "--set", "costExport.cloud=aws",
        "--set", "costExport.aws.curExportPath=s3://test/cur/export/data",
        "--set", "dataExplorer.enabled=true",
    ], capture_output=True, text=True, check=True).stdout) if d]


def restricted(pod, container):
    pod, container = pod or {}, container or {}
    seccomp = (container.get("seccompProfile") or pod.get("seccompProfile") or {}).get("type")
    return (
        container.get("allowPrivilegeEscalation") is False
        and "ALL" in ((container.get("capabilities") or {}).get("drop") or [])
        and container.get("runAsNonRoot", pod.get("runAsNonRoot")) is True
        and seccomp in ("RuntimeDefault", "Localhost")
    )


class RestrictedChartWorkloadsTest(unittest.TestCase):
    # Namespaces enforce Restricted by default, so a pod without these contexts is rejected at
    # admission; a hook Job that is rejected holds the whole Helm upgrade until it times out.
    def test_every_pod_template_passes_restricted(self):
        failing = []
        for doc in render():
            kind = doc.get("kind")
            if kind in ("Deployment", "StatefulSet", "DaemonSet", "Job"):
                spec = doc["spec"]["template"]["spec"]
            elif kind == "CronJob":
                spec = doc["spec"]["jobTemplate"]["spec"]["template"]["spec"]
            else:
                continue
            for c in spec.get("containers", []) + spec.get("initContainers", []):
                if not restricted(spec.get("securityContext"), c.get("securityContext")):
                    failing.append(f'{kind}/{doc["metadata"]["name"]}/{c["name"]}')
        self.assertEqual(failing, [])

    def test_cost_export_spark_pods_pass_restricted(self):
        app = next(d for d in render() if d.get("kind") == "ScheduledSparkApplication")["spec"]["template"]
        for role in ("driver", "executor"):
            self.assertTrue(restricted(app[role]["podSecurityContext"], app[role]["securityContext"]), role)
        for init in app["driver"].get("initContainers", []):
            self.assertTrue(restricted(app["driver"]["podSecurityContext"], init["securityContext"]), init["name"])


if __name__ == "__main__":
    unittest.main()
