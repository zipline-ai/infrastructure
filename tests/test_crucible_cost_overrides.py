"""Check canary scope, preservation of configuration, and repeatable pulls."""

import copy
import json
import subprocess
import unittest
from pathlib import Path


FILTER = Path(__file__).resolve().parents[1] / "aws/zipline-orchestration/crucible-cost-overrides.jq"


def apply(config):
    return json.loads(subprocess.check_output(
        ["jq", "-f", str(FILTER)], input=json.dumps(config), text=True,
    ))


class CrucibleCostOverridesTest(unittest.TestCase):
    def config(self):
        return {
            "aws": {"eks_instance_type": "m5a.xlarge", "eks_desired_size": 3,
                    "karpenter": {"node_pools": {"system": {"enabled": True}}}},
            "orchestration": {
                "deployment": {"customer_name": "crucible"},
                "ingress": {"domain": "crucible-aws.zipline.ai"},
                "extra_values": [
                    {"compute": {"warmPool": {"enabled": True, "replicas": 2}}},
                    {"orchestration": {"hub": {"image": "example"}}},
                    {"compute": {"warmPool": {"enabled": True}}},
                ],
            },
        }

    def test_only_intended_fields_change_and_reapplying_is_idempotent(self):
        config = self.config()
        expected = copy.deepcopy(config)
        expected["aws"]["eks_instance_type"] = "m5a.large"
        for index in (0, 2):
            expected["orchestration"]["extra_values"][index]["compute"]["warmPool"]["enabled"] = False
        result = apply(config)
        self.assertEqual(result, expected)
        self.assertEqual(apply(result), result)

    def test_other_environments_unchanged(self):
        for section, key in (("deployment", "customer_name"), ("ingress", "domain")):
            config = self.config()
            config["orchestration"][section][key] = "other"
            self.assertEqual(apply(config), config)

    def test_missing_warm_pool_gets_explicit_override(self):
        for values in (None, [], [{"compute": {"other": True}}]):
            config = self.config()
            config["orchestration"]["extra_values"] = values
            result = apply(config)
            self.assertEqual(result["orchestration"]["extra_values"],
                             (values or []) + [{"compute": {"warmPool": {"enabled": False}}}])
            self.assertEqual(apply(result), result)


if __name__ == "__main__":
    unittest.main()
