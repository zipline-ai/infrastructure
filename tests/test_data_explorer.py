"""Render the chart with Helm: python3 -m unittest discover -s tests."""

from pathlib import Path
import re
import subprocess
import unittest


CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"


class DataExplorerTest(unittest.TestCase):
    def test_toggle(self):
        for enabled in (None, False, True):
            with self.subTest(enabled=enabled):
                command = [
                    "helm", "template", "test", str(CHART),
                    "--set", "global.customer_name=test",
                    "--set", "database.host=postgres",
                    "--set", "polaris.bootstrap.rbac.catalog.storage.type=S3",
                    "--set", "orchestration.hub.image=test/hub",
                    "--set", "orchestration.hub.verticleClass=test.Hub",
                    "--set", "orchestration.eval.image=test/eval",
                ]
                if enabled is not None:
                    command += ["--set", f"dataExplorer.enabled={str(enabled).lower()}"]
                rendered = subprocess.check_output(command, text=True)
                self.assertEqual("name: starrocks-catalog-init" in rendered, bool(enabled))
                flag = re.search(r'name: DATA_EXPLORER\s+value: "(true|false)"', rendered)
                self.assertIsNotNone(flag)
                self.assertEqual(flag.group(1), str(bool(enabled)).lower())
                self.assertEqual("name: STARROCKS_HOST" in rendered, bool(enabled))

    def test_polaris_catalog_auth_properties(self):
        base = [
            "helm", "template", "test", str(CHART),
            "--set", "global.customer_name=test",
            "--set", "database.host=postgres",
            "--set", "polaris.bootstrap.rbac.catalog.storage.type=AZURE",
            "--set", "orchestration.hub.image=test/hub",
            "--set", "orchestration.hub.verticleClass=test.Hub",
            "--set", "orchestration.eval.image=test/eval",
            "--set", "dataExplorer.enabled=true",
        ]

        default_rendered = subprocess.check_output(base, text=True)
        self.assertIn('"iceberg.catalog.vended-credentials-enabled" = "true",', default_rendered)
        self.assertIn('"iceberg.catalog.header.X-Iceberg-Access-Delegation" = "vended-credentials"', default_rendered)

        workload_id_rendered = subprocess.check_output(
            base + [
                "--set", "starrocks.polarisCatalog.vendedCredentials=false",
                "--set", "starrocks.polarisCatalog.extraProperties.azure\\.adls2\\.oauth2_token_file=/var/run/secrets/azure/tokens/azure-identity-token",
                "--set", "starrocks.polarisCatalog.extraProperties.azure\\.adls2\\.oauth2_client_id=client-id-123",
                "--set", "starrocks.polarisCatalog.extraProperties.azure\\.adls2\\.oauth2_tenant_id=tenant-id-456",
            ],
            text=True,
        )
        self.assertIn('"iceberg.catalog.vended-credentials-enabled" = "false",', workload_id_rendered)
        self.assertNotIn("X-Iceberg-Access-Delegation", workload_id_rendered)
        self.assertIn(
            '"azure.adls2.oauth2_client_id" = "client-id-123",\n'
            '                "azure.adls2.oauth2_tenant_id" = "tenant-id-456",\n'
            '                "azure.adls2.oauth2_token_file" = "/var/run/secrets/azure/tokens/azure-identity-token"\n'
            '              );',
            workload_id_rendered,
        )


if __name__ == "__main__":
    unittest.main()
