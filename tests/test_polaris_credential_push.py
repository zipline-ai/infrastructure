"""Jobs read the Polaris engine credential from the cloud vault, so the chart copies it there."""
import unittest

from test_polaris_token_broker import render


def push_secrets(docs):
    return [d for d in docs if d["kind"] == "PushSecret"]


class PolarisCredentialPushTest(unittest.TestCase):
    def test_no_push_by_default(self):
        self.assertEqual(push_secrets(render()), [])

    def test_pushes_the_runtime_client_credential_to_the_secret_store(self):
        docs = render({
            "bootstrap": {
                "rbac": {"catalog": {"storage": {"type": "S3"}}},
                "runtimeClient": {
                    "credentialsSecret": {"name": "polaris-client-credentials", "key": "OC_CREDENTIAL"},
                    "pushToSecretStore": {"remoteKey": "test-polaris-engine-credential"},
                },
            },
        })
        [push] = push_secrets(docs)
        spec = push["spec"]
        self.assertEqual(push["apiVersion"], "external-secrets.io/v1alpha1")
        self.assertEqual(spec["selector"], {"secret": {"name": "polaris-client-credentials"}})
        self.assertEqual(spec["secretStoreRefs"], [{"name": "zipline-secret-store", "kind": "SecretStore"}])
        self.assertEqual(spec["data"], [{"match": {
            "secretKey": "OC_CREDENTIAL", "remoteRef": {"remoteKey": "test-polaris-engine-credential"}}}])
        # Terraform owns the cloud secret: removing the PushSecret must not delete it.
        self.assertEqual(spec["deletionPolicy"], "None")
        self.assertEqual(spec["updatePolicy"], "Replace")
        # The source Secret must exist before the PushSecret, as both are in this release.
        self.assertNotIn("metadata", spec["data"][0])
        source = next(d for d in docs if d["kind"] == "Secret" and d["metadata"]["name"] == "polaris-client-credentials")
        self.assertIn("OC_CREDENTIAL", source.get("data", {}) or source.get("stringData", {}))


    def test_passes_provider_metadata_through(self):
        metadata = {"apiVersion": "kubernetes.external-secrets.io/v1alpha1", "kind": "PushSecretMetadata",
                    "spec": {"labels": {"managed-by": "external-secrets", "goog-terraform-provisioned": "true"}}}
        [push] = push_secrets(render({
            "bootstrap": {
                "rbac": {"catalog": {"storage": {"type": "S3"}}},
                "runtimeClient": {"pushToSecretStore": {"remoteKey": "x", "metadata": metadata}},
            },
        }))
        self.assertEqual(push["spec"]["data"][0]["metadata"], metadata)


if __name__ == "__main__":
    unittest.main()
