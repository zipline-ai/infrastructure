"""StarRocks FE and CN pods must be admissible in a Restricted namespace."""

from pathlib import Path
import subprocess
import unittest

import yaml

CHART = Path(__file__).resolve().parents[1] / "charts/zipline-orchestration"
NAME = "test-zipline-orchestration-starrocks-seccomp"


def render(starrocks=None, data_explorer=True):
    values = {
        "global": {"customer_name": "test"},
        "database": {"host": "db.example.com"},
        "orchestration": {
            "hub": {"image": "ziplineai/hub", "verticleClass": "example.Hub"},
            "eval": {"image": "ziplineai/eval"},
        },
        "polaris": {"bootstrap": {"rbac": {"catalog": {"storage": {"type": "S3"}}}}},
        "dataExplorer": {"enabled": data_explorer},
        "starrocks": starrocks or {},
    }
    result = subprocess.run(
        ["helm", "template", "test", str(CHART), "--namespace", "zipline-system", "-f", "-"],
        input=yaml.safe_dump(values), text=True, capture_output=True, check=True,
    )
    return {
        doc["kind"]: doc for doc in yaml.safe_load_all(result.stdout)
        if doc and doc["kind"].startswith("MutatingAdmissionPolicy")
    }


class StarRocksRestrictedTest(unittest.TestCase):
    def test_policy_is_limited_to_starrocks_pods_in_this_namespace(self):
        documents = render({"restrictedPodSecurity": True})
        policy = documents["MutatingAdmissionPolicy"]
        self.assertEqual(policy["metadata"]["name"], NAME)
        match = policy["spec"]["matchConstraints"]
        self.assertEqual(
            match["namespaceSelector"]["matchLabels"], {"kubernetes.io/metadata.name": "zipline-system"})
        self.assertEqual(
            match["objectSelector"]["matchExpressions"],
            [{"key": "app.starrocks.ownerreference/name", "operator": "Exists"}])
        self.assertEqual(
            match["resourceRules"],
            [{"apiGroups": [""], "apiVersions": ["v1"], "operations": ["CREATE"], "resources": ["pods"]}])
        self.assertEqual(documents["MutatingAdmissionPolicyBinding"]["spec"]["policyName"], NAME)

    def test_no_policy_by_default_or_without_data_explorer(self):
        self.assertEqual(render(), {})
        self.assertEqual(render({"restrictedPodSecurity": True}, data_explorer=False), {})


if __name__ == "__main__":
    unittest.main()
