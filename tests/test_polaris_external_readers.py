"""Render the chart with Helm: python3 -m unittest discover -s tests."""

import json
from pathlib import Path
import subprocess
import unittest


CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"

READER = {
    "principal": "coinbase-reader",
    "catalogGrants": ["TABLE_READ_DATA", "TABLE_LIST"],
    "namespaces": [{"name": "default", "grants": ["TABLE_READ_DATA"]}],
}


def render(readers):
    command = [
        "helm", "template", "test", str(CHART),
        "--set", "global.customer_name=test",
        "--set", "database.host=postgres",
        "--set", "polaris.bootstrap.rbac.catalog.storage.type=S3",
        "--set", "orchestration.hub.image=test/hub",
        "--set", "orchestration.hub.verticleClass=test.Hub",
        "--set", "orchestration.eval.image=test/eval",
    ]
    if readers is not None:
        command += ["--set-json", f"polaris.bootstrap.externalReaders={json.dumps(readers)}"]
    return subprocess.run(command, capture_output=True, text=True)


def reader_env(rendered):
    """The POLARIS_EXTERNAL_READERS value, parsed back out of the rendered job."""
    for index, line in enumerate(rendered.splitlines()):
        if line.strip() == "- name: POLARIS_EXTERNAL_READERS":
            value = rendered.splitlines()[index + 1].split("value:", 1)[1].strip()
            return json.loads(json.loads(value))
    raise AssertionError("POLARIS_EXTERNAL_READERS not rendered")


class PolarisExternalReadersTest(unittest.TestCase):
    def test_absent_by_default(self):
        result = render(None)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(reader_env(result.stdout), [])

    def test_defaults_resolved_in_the_chart(self):
        result = render([READER])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            reader_env(result.stdout),
            [{
                "principal": "coinbase-reader",
                "principalRole": "coinbase-reader",
                "catalogRole": "coinbase-reader",
                "catalogGrants": ["TABLE_READ_DATA", "TABLE_LIST"],
                "namespaces": [{"name": "default", "grants": ["TABLE_READ_DATA"]}],
                "secretName": "polaris-coinbase-reader-credentials",
                "secretKey": "CREDENTIAL",
            }],
        )

    def test_reader_secret_is_patchable(self):
        # The bootstrap job re-reads the secret it wrote on every upgrade, so a
        # reader whose secret is missing from the Role works once and then fails.
        result = render([READER])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            '["polaris-client-credentials","polaris-coinbase-reader-credentials"]',
            result.stdout,
        )

    def test_engine_catalog_role_is_refused(self):
        result = render([dict(READER, catalogRole="polaris-engine")])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must not reuse the engine catalog role", result.stderr)

    def test_write_privileges_are_refused(self):
        for reader in (
            dict(READER, catalogGrants=["TABLE_READ_DATA", "TABLE_WRITE_DATA"]),
            dict(READER, namespaces=[{"name": "default", "grants": ["TABLE_CREATE"]}]),
            dict(READER, catalogGrants=["CATALOG_MANAGE_CONTENT"]),
        ):
            with self.subTest(reader=reader):
                result = render([reader])
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("may only be granted read privileges", result.stderr)


if __name__ == "__main__":
    unittest.main()
