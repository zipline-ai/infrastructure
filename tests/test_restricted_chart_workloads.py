"""Render the chart with Helm: python3 -m unittest discover -s tests."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import yaml


CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"


def render(*extra, chart=CHART):
    return [d for d in yaml.safe_load_all(subprocess.run([
        "helm", "template", "test", str(chart), "--namespace", "zipline-system",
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
        *extra,
    ], capture_output=True, text=True, check=True).stdout) if d]


def restricted(pod, container):
    pod, container = pod or {}, container or {}
    seccomp = (container.get("seccompProfile") or pod.get("seccompProfile") or {}).get("type")
    return (
        container.get("allowPrivilegeEscalation") is False
        and "ALL" in ((container.get("capabilities") or {}).get("drop") or [])
        and container.get("runAsNonRoot", pod.get("runAsNonRoot")) is True
        # An explicit root UID is rejected even with runAsNonRoot set.
        and pod.get("runAsUser") != 0
        and container.get("runAsUser") != 0
        and seccomp in ("RuntimeDefault", "Localhost")
    )


def failing_containers(docs):
    failing = []
    for doc in docs:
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
    return failing


class RestrictedChartWorkloadsTest(unittest.TestCase):
    # Namespaces enforce Restricted by default, so a pod without these contexts is rejected at
    # admission; a hook Job that is rejected holds the whole Helm upgrade until it times out.
    def test_every_pod_template_passes_restricted(self):
        self.assertEqual(failing_containers(render()), [])

    def test_webhook_gate_passes_restricted(self):
        docs = render("--set", "spark-operator.webhook.enable=true")
        self.assertTrue(any(d["metadata"]["name"] == "cost-export-webhook-gate" for d in docs))
        self.assertEqual(failing_containers(docs), [])

    def test_cost_export_cleanup_passes_restricted(self):
        # The cleanup Job renders only when `lookup` finds a leftover schedule, and `helm template` has
        # no cluster to look in, so render a copy of the chart with that condition forced on.
        with tempfile.TemporaryDirectory() as tmp:
            chart = Path(tmp) / "chart"
            shutil.copytree(CHART, chart)
            template = chart / "templates/cost-export-cleanup.yaml"
            lookup = '{{- if lookup "sparkoperator.k8s.io/v1beta2" "ScheduledSparkApplication" $ce.namespace "cost-export" }}'
            text = template.read_text()
            self.assertIn(lookup, text)
            template.write_text(text.replace(lookup, "{{- if true }}"))
            docs = render("--set", "costExport.enabled=false", chart=chart)
        self.assertTrue(any(d["kind"] == "Job" and d["metadata"]["name"] == "cost-export-cleanup" for d in docs))
        self.assertEqual(failing_containers(docs), [])

    def test_predicate_rejects_root_uid(self):
        pod = {"runAsNonRoot": True, "seccompProfile": {"type": "RuntimeDefault"}}
        container = {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}}
        self.assertTrue(restricted(pod, container))
        self.assertTrue(restricted(pod, {**container, "runAsUser": 10000}))
        self.assertFalse(restricted(pod, {**container, "runAsUser": 0}))
        self.assertFalse(restricted({**pod, "runAsUser": 0}, container))

    def test_namespace_entry_overrides_default_labels(self):
        key = "pod-security.kubernetes.io/enforce"
        values = {"compute": {
            "namespaceDefaults": {"labels": {key: "restricted"}, "annotations": {"example.com/owner": "default"}},
            "namespaces": [
                {"name": "team-a", "labels": {key: "baseline"}, "annotations": {"example.com/owner": "a"}},
                {"name": "team-b"},
            ],
        }}
        with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
            yaml.safe_dump(values, f)
            f.flush()
            docs = render("-f", f.name)
        namespaces = {d["metadata"]["name"]: d["metadata"] for d in docs if d["kind"] == "Namespace"}
        self.assertEqual(namespaces["team-a"]["labels"][key], "baseline")
        self.assertEqual(namespaces["team-b"]["labels"][key], "restricted")
        self.assertEqual(namespaces["team-a"]["annotations"]["example.com/owner"], "a")
        self.assertEqual(namespaces["team-b"]["annotations"]["example.com/owner"], "default")

    def test_cost_export_spark_pods_pass_restricted(self):
        app = next(d for d in render() if d.get("kind") == "ScheduledSparkApplication")["spec"]["template"]
        for role in ("driver", "executor"):
            pod = app[role]["template"]["spec"]
            for c in pod["containers"] + pod.get("initContainers", []):
                self.assertTrue(restricted(pod["securityContext"], c["securityContext"]), f'{role}/{c["name"]}')


if __name__ == "__main__":
    unittest.main()
