"""Exercise the rendered Polaris bootstrap job's external credential reconciliation."""
import ast
import subprocess
import textwrap
import unittest
from unittest.mock import Mock, call

from test_polaris_eval_restart import CHART


class PolarisExternalRuntimeCredentialsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        rendered = subprocess.run(
            [
                "helm", "template", "test", str(CHART),
                "--set", "global.customer_name=test,database.host=postgres",
                "--set", "polaris.bootstrap.rbac.catalog.storage.type=S3",
                "--set", "orchestration.hub.image=hub,orchestration.hub.verticleClass=test,orchestration.eval.image=eval",
                "--set", "polaris.bootstrap.credentialsSecret.create=false",
                "--set", "polaris.bootstrap.runtimeClient.credentialsSecret.create=false",
            ],
            text=True, capture_output=True, check=True,
        ).stdout
        script = rendered.split("python - <<'PY'\n", 1)[1].split("\n              PY", 1)[0]
        cls.script = ast.parse(textwrap.dedent(script))

    def setUp(self):
        helper = next(
            node for node in self.script.body
            if isinstance(node, ast.FunctionDef) and node.name == "reconcile_external_runtime_credential"
        )
        self.api = Mock()
        self.reset = Mock(return_value=(True, 200, {}, ""))
        self.accepts = Mock(return_value=True)
        self.assign = Mock()
        env = {
            "http_json": self.api,
            "try_http_json": self.reset,
            "runtime_credential_accepted": self.accepts,
            "assign_principal_role": self.assign,
            "read_kubernetes_secret_credential": Mock(return_value="external-id:external-secret"),
            "runtime_client_principal": "chronon",
            "runtime_client_principal_role": "chronon-engine",
            "runtime_client_secret_name": "polaris-client-credentials",
            "runtime_client_secret_key": "OC_CREDENTIAL",
            "management_api_url": "http://polaris/api/management/v1",
            "quote_path": lambda value: value,
            "token": "bootstrap-token",
        }
        exec(compile(ast.Module(body=[helper], type_ignores=[]), "<bootstrap>", "exec"), env)
        self.reconcile = env[helper.name]

    def test_fresh_install_creates_principal_and_sets_external_credential(self):
        self.api.side_effect = [(404, None), (201, {})]
        self.reconcile()
        principal_url = "http://polaris/api/management/v1/principals/chronon"
        self.assertEqual(self.api.call_args_list, [
            call("GET", principal_url, token="bootstrap-token", ok=(200,), retry_not_found=True),
            call("POST", principal_url.rsplit("/", 1)[0], token="bootstrap-token",
                 body={"principal": {"name": "chronon"}}, ok=(201,), retry_conflict=True),
        ])
        self.reset.assert_called_once_with(
            "POST", f"{principal_url}/reset", token="bootstrap-token",
            body={"clientId": "external-id", "clientSecret": "external-secret"},
        )
        self.assign.assert_called_once_with("chronon", "chronon-engine")
        self.accepts.assert_called_once_with("external-id:external-secret")

    def test_existing_credential_is_reconciled_only_when_rejected(self):
        self.api.return_value = (200, {"clientId": "external-id"})
        self.reconcile()
        self.reset.assert_not_called()

        self.accepts.side_effect = [False, True]
        self.reconcile()
        self.reset.assert_called_once()

    def test_does_not_reset_on_token_endpoint_failure(self):
        self.api.return_value = (200, {"clientId": "external-id"})
        self.accepts.side_effect = RuntimeError("token endpoint unavailable")
        with self.assertRaisesRegex(RuntimeError, "token endpoint unavailable"):
            self.reconcile()
        self.reset.assert_not_called()
