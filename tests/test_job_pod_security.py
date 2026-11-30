"""The chart publishes the security contexts the Hub puts on job pods, following the enforce label."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
CHART = ROOT / "charts/zipline-orchestration"
MODULE = ROOT / "modules/zipline-orchestration/main.tf"
TERRAFORM = os.environ.get("TERRAFORM") or shutil.which("terraform") or shutil.which("tofu")
ENFORCE = "pod-security.kubernetes.io/enforce"
RESTRICTED = {"labels": {ENFORCE: "restricted"}}


def template(compute):
    values = {
        "global": {"customer_name": "test"},
        "database": {"host": "postgres"},
        "polaris": {"bootstrap": {"rbac": {"catalog": {"storage": {"type": "S3"}}}}},
        "orchestration": {
            "hub": {"image": "test/hub", "verticleClass": "test.Hub"},
            "eval": {"image": "test/eval"},
        },
        "compute": compute,
    }
    return subprocess.run(
        ["helm", "template", "test", str(CHART), "--namespace", "zipline-system", "-f", "-"],
        input=yaml.safe_dump(values), text=True, capture_output=True,
    )


def documents(compute):
    result = template(compute)
    if result.returncode:
        raise AssertionError(result.stderr)
    return [doc for doc in yaml.safe_load_all(result.stdout) if doc]


def pod_security(compute):
    config_map = next(
        doc for doc in documents(compute)
        if doc["kind"] == "ConfigMap" and doc["metadata"]["name"].endswith("-compute-namespace-template")
    )
    return json.loads(config_map["data"]["podSecurity.json"])


def expected(uid):
    return {
        "pod": {
            "runAsNonRoot": True, "runAsUser": uid, "fsGroup": uid,
            "seccompProfile": {"type": "RuntimeDefault"},
        },
        "container": {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}},
    }


DEFAULTS = {"spark": expected(185), "flink": expected(9999), "ray": expected(1000)}


class JobPodSecurityTest(unittest.TestCase):
    def test_off_without_an_enforce_label(self):
        self.assertEqual(pod_security({}), {})
        for labels in (
            {ENFORCE: "baseline"},
            {"pod-security.kubernetes.io/warn": "restricted", "pod-security.kubernetes.io/audit": "restricted"},
        ):
            with self.subTest(labels=labels):
                self.assertEqual(pod_security({"namespaceDefaults": {"labels": labels}}), {})

    def test_namespace_default_label_turns_it_on(self):
        self.assertEqual(pod_security({"namespaceDefaults": RESTRICTED}), DEFAULTS)

    def test_single_namespace_label_turns_it_on(self):
        namespaces = [{"name": "zipline-default"}, {"name": "zipline-risk", **RESTRICTED}]
        self.assertEqual(pod_security({"namespaces": namespaces}), DEFAULTS)

    def test_enabled_turns_it_on_without_a_label(self):
        self.assertEqual(pod_security({"podSecurity": {"enabled": True}}), DEFAULTS)
        self.assertEqual(pod_security({"podSecurity": {"enabled": None}, "namespaceDefaults": RESTRICTED}), DEFAULTS)

    def test_enabled_false_is_rejected(self):
        for compute in ({}, {"namespaceDefaults": RESTRICTED}):
            result = template({**compute, "podSecurity": {"enabled": False}})
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("compute.podSecurity.enabled must be true or unset", result.stderr)

    def test_overrides_keep_the_other_defaults(self):
        rendered = pod_security({
            "namespaceDefaults": RESTRICTED,
            "podSecurity": {
                "spark": {"pod": {"runAsUser": 1234}},
                "ray": {"container": {"readOnlyRootFilesystem": True}},
            },
        })
        spark = expected(185)
        spark["pod"]["runAsUser"] = 1234
        ray = expected(1000)
        ray["container"]["readOnlyRootFilesystem"] = True
        self.assertEqual(rendered, {"spark": spark, "flink": expected(9999), "ray": ray})

    def test_change_restarts_the_hub(self):
        def checksum(compute):
            hub = next(doc for doc in documents(compute) if doc["metadata"]["name"] == "zipline-orchestration-hub"
                       and doc["kind"] == "Deployment")
            return hub["spec"]["template"]["metadata"]["annotations"]["checksum/compute-namespace-template"]
        self.assertNotEqual(checksum({}), checksum({"podSecurity": {"enabled": True}}))

    def test_terraform_passes_pod_security_to_the_chart(self):
        source = MODULE.read_text()
        self.assertRegex(source, r"podSecurity\s+= local\.compute\.pod_security\n")
        self.assertRegex(source, r"pod_security\s+= \{\}\n")
        values = {"enabled": None, "spark": {"pod": {"runAsUser": 1234}}}
        with tempfile.TemporaryDirectory(prefix="job-pod-security-") as directory:
            (Path(directory) / "main.tf").write_text(
                "locals {\n  values = yamlencode({ podSecurity = { enabled = null, spark = { pod = { runAsUser = 1234 } } } })\n}\n")
            result = subprocess.run([TERRAFORM, "console", "-no-color"], cwd=directory,
                                    input="jsonencode(local.values)\n", text=True, capture_output=True, check=True)
        encoded = yaml.safe_load(json.loads(json.loads(result.stdout)))
        self.assertEqual(encoded["podSecurity"], values)
        rendered = pod_security({"namespaceDefaults": RESTRICTED, **encoded})
        self.assertEqual(rendered["spark"]["pod"]["runAsUser"], 1234)
        self.assertEqual(rendered["spark"]["pod"]["fsGroup"], 185)


if __name__ == "__main__":
    unittest.main()
