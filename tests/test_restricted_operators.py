"""The bundled Flink and StarRocks operators must pass Restricted Pod Security."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TERRAFORM = os.environ.get("TERRAFORM") or shutil.which("terraform")


def body(source, header):
    start = source.index(header) + len(header)
    depth = 1
    for end in range(start, len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start:end]
    raise AssertionError("Unclosed HCL block: " + header)


def evaluate(definitions, expression):
    with tempfile.TemporaryDirectory(prefix="restricted-operators-") as directory:
        (Path(directory) / "main.tf").write_text(definitions)
        result = subprocess.run(
            [TERRAFORM, "console", "-no-color"], cwd=directory,
            input="jsonencode(" + expression + ")\n", text=True, capture_output=True, check=True,
        )
    return json.loads(json.loads(result.stdout))


class RestrictedOperatorsTest(unittest.TestCase):
    def assert_restricted_container(self, context):
        self.assertIs(context["allowPrivilegeEscalation"], False)
        self.assertEqual(context["capabilities"], {"drop": ["ALL"]})

    def test_flink_operator(self):
        source = (ROOT / "modules/zipline-kubernetes-addons/main.tf").read_text()
        values = evaluate(
            'variable "flink_operator_values" {\n  default = {}\n}\nlocals {\n  values = merge({'
            + body(source, "flink_operator_values = merge({") + "}, var.flink_operator_values)\n}\n",
            "local.values",
        )
        self.assertIs(values["podSecurityContext"]["runAsNonRoot"], True)
        self.assertEqual(values["podSecurityContext"]["seccompProfile"], {"type": "RuntimeDefault"})
        self.assert_restricted_container(values["operatorSecurityContext"])

    def test_starrocks_operator(self):
        source = (ROOT / "modules/zipline-orchestration/main.tf").read_text()
        context = evaluate(
            "locals {\n  context = {" + body(source, "        securityContext = {") + "}\n}\n", "local.context",
        )
        self.assertIs(context["runAsNonRoot"], True)
        self.assertIs(context["readOnlyRootFilesystem"], True)
        self.assertEqual(context["seccompProfile"], {"type": "RuntimeDefault"})
        self.assert_restricted_container(context)
