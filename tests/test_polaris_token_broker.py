"""Polaris signs tokens with an RSA key pair that must survive restarts, or running Spark jobs fail with 401s."""
import subprocess
import unittest

import yaml

from test_fetcher_metrics import CHART


def render(polaris_extra=None, check=True):
    polaris = {
        "bootstrap": {"rbac": {"catalog": {"storage": {"type": "S3"}}}},
        # Terraform creates this Secret and passes its name; see modules/zipline-orchestration.
        "tokenBroker": {"secretName": "polaris-token-broker"},
    }
    polaris.update(polaris_extra or {})
    values = {
        "global": {"customer_name": "test", "version": "test"},
        "database": {"host": "postgres"},
        "compute": {"objectStore": {"bucket": "test"}},
        "polaris": polaris,
        "orchestration": {"hub": {"image": "hub", "verticleClass": "test"}, "eval": {"image": "eval"}},
    }
    result = subprocess.run(
        ["helm", "template", "test", str(CHART), "-f", "-"],
        input=yaml.safe_dump(values), text=True, capture_output=True, check=check,
    )
    if not check:
        return result
    return [d for d in yaml.safe_load_all(result.stdout) if d]


def find(docs, kind, name):
    return next(d for d in docs if d["kind"] == kind and d["metadata"]["name"] == name)


def polaris_pod_spec(docs):
    deployments = [d for d in docs if d["kind"] == "Deployment" and
                   any(c["name"] == "polaris" for c in d["spec"]["template"]["spec"]["containers"])]
    assert len(deployments) == 1, [d["metadata"]["name"] for d in deployments]
    return deployments[0]["spec"]["template"]["spec"]


def polaris_container(docs):
    return next(c for c in polaris_pod_spec(docs)["containers"] if c["name"] == "polaris")


def polaris_server_env(docs):
    return {e["name"]: e for e in polaris_container(docs)["env"]}


class PolarisTokenBrokerTest(unittest.TestCase):
    def test_server_signs_with_the_mounted_rsa_key_pair(self):
        docs = render()
        config = find(docs, "ConfigMap", "polaris-config")["data"]["application.properties"].splitlines()
        self.assertIn("polaris.authentication.token-broker.type=rsa-key-pair", config)
        self.assertIn(
            "polaris.authentication.token-broker.rsa-key-pair.private-key-file=/etc/polaris/token-broker/private.pem",
            config)
        self.assertIn(
            "polaris.authentication.token-broker.rsa-key-pair.public-key-file=/etc/polaris/token-broker/public.pem",
            config)

        volume = next(v for v in polaris_pod_spec(docs)["volumes"] if v["name"] == "polaris-token-broker")
        self.assertEqual(volume["secret"]["secretName"], "polaris-token-broker")
        self.assertEqual({i["key"] for i in volume["secret"]["items"]}, {"private.pem", "public.pem"})
        mount = next(m for m in polaris_container(docs)["volumeMounts"] if m["name"] == "polaris-token-broker")
        self.assertEqual(mount["mountPath"], "/etc/polaris/token-broker")
        self.assertTrue(mount["readOnly"])

    def test_chart_no_longer_generates_a_symmetric_key(self):
        docs = render()
        self.assertEqual([d for d in docs if d["kind"] == "Secret" and d["metadata"]["name"] == "polaris-token-broker"],
                         [])
        self.assertNotIn("POLARIS_AUTHENTICATION_TOKEN_BROKER_SYMMETRIC_KEY_SECRET", polaris_server_env(docs))

    def test_secret_name_is_required(self):
        result = render({"tokenBroker": {"secretName": ""}}, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("polaris.tokenBroker.secretName is required", result.stderr)

    def test_numeric_looking_secret_name_stays_a_string(self):
        volume = next(v for v in polaris_pod_spec(render({"tokenBroker": {"secretName": "12345"}}))["volumes"]
                      if v["name"] == "polaris-token-broker")
        self.assertEqual(volume["secret"]["secretName"], "12345")


if __name__ == "__main__":
    unittest.main()
