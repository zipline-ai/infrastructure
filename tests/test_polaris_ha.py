"""Polaris HA deployment: 3 zone-spread replicas, zero-downtime rollouts, PDB, anti-affinity, no CPU limit, 5s probes."""
import unittest

from test_polaris_token_broker import find, polaris_server_env, render


class PolarisHATest(unittest.TestCase):
    def test_defaults_render_ha_deployment_and_pdb(self):
        docs = render()
        deploy = find(docs, "Deployment", "zipline-polaris")
        spec = deploy["spec"]

        self.assertEqual(spec["replicas"], 3)
        self.assertEqual(
            spec["strategy"],
            {"type": "RollingUpdate", "rollingUpdate": {"maxUnavailable": 0, "maxSurge": 1}},
        )

        pod_spec = spec["template"]["spec"]
        anti_terms = pod_spec["affinity"]["podAntiAffinity"]["preferredDuringSchedulingIgnoredDuringExecution"]
        self.assertEqual(len(anti_terms), 1)
        self.assertEqual(anti_terms[0]["weight"], 100)
        self.assertEqual(anti_terms[0]["podAffinityTerm"]["topologyKey"], "kubernetes.io/hostname")
        self.assertEqual(anti_terms[0]["podAffinityTerm"]["labelSelector"]["matchLabels"], {"app": "polaris"})

        self.assertEqual(
            pod_spec["topologySpreadConstraints"],
            [{"topologyKey": "topology.kubernetes.io/zone", "maxSkew": 1, "whenUnsatisfiable": "ScheduleAnyway",
              "labelSelector": {"matchLabels": {"app": "polaris"}}}],
        )

        container = next(c for c in pod_spec["containers"] if c["name"] == "polaris")
        self.assertEqual(container["resources"]["requests"], {"cpu": "4", "memory": "8Gi"})
        self.assertEqual(container["resources"]["limits"], {"memory": "8Gi"})
        self.assertNotIn("cpu", container["resources"]["limits"])

        self.assertEqual(container["readinessProbe"]["timeoutSeconds"], 5)
        self.assertEqual(container["readinessProbe"]["periodSeconds"], 5)
        self.assertEqual(container["readinessProbe"]["failureThreshold"], 3)
        self.assertEqual(container["livenessProbe"]["timeoutSeconds"], 5)
        self.assertEqual(container["livenessProbe"]["periodSeconds"], 10)
        self.assertEqual(container["livenessProbe"]["failureThreshold"], 5)

        # run-java.sh turns JAVA_MAX_MEM_RATIO into -XX:MaxRAMPercentage: 75% of 8Gi is a 6Gi max heap
        self.assertEqual(polaris_server_env(docs)["JAVA_MAX_MEM_RATIO"]["value"], "75")

        pdb = find(docs, "PodDisruptionBudget", "polaris-pdb")
        self.assertEqual(pdb["spec"]["maxUnavailable"], 1)
        self.assertNotIn("minAvailable", pdb["spec"])
        self.assertEqual(pdb["spec"]["selector"]["matchLabels"], {"app": "polaris"})

    def test_pdb_omitted_for_single_replica(self):
        docs = render({"replicas": 1})
        deploy = find(docs, "Deployment", "zipline-polaris")
        self.assertEqual(deploy["spec"]["replicas"], 1)
        pdbs = [d for d in docs if d["kind"] == "PodDisruptionBudget" and d["metadata"]["name"] == "polaris-pdb"]
        self.assertEqual(pdbs, [])

    def test_probes_and_pdb_are_configurable(self):
        docs = render(
            {
                "replicas": 3,
                "podDisruptionBudget": {"minAvailable": 2},
                "readinessProbe": {"timeoutSeconds": 8, "failureThreshold": 4},
                "livenessProbe": {"timeoutSeconds": 10, "failureThreshold": 6},
            }
        )
        pdb = find(docs, "PodDisruptionBudget", "polaris-pdb")
        self.assertEqual(pdb["spec"]["minAvailable"], 2)
        self.assertNotIn("maxUnavailable", pdb["spec"])

        deploy = find(docs, "Deployment", "zipline-polaris")
        container = next(c for c in deploy["spec"]["template"]["spec"]["containers"] if c["name"] == "polaris")
        self.assertEqual(container["readinessProbe"]["timeoutSeconds"], 8)
        self.assertEqual(container["readinessProbe"]["failureThreshold"], 4)
        self.assertEqual(container["livenessProbe"]["timeoutSeconds"], 10)
        self.assertEqual(container["livenessProbe"]["failureThreshold"], 6)


    def test_explicit_zero_disruption_budget_is_honoured(self):
        pdb = find(render({"podDisruptionBudget": {"maxUnavailable": 0}}), "PodDisruptionBudget", "polaris-pdb")
        self.assertEqual(pdb["spec"]["maxUnavailable"], 0)
        pdb = find(render({"podDisruptionBudget": {"minAvailable": 0}}), "PodDisruptionBudget", "polaris-pdb")
        self.assertEqual(pdb["spec"]["minAvailable"], 0)


if __name__ == "__main__":
    unittest.main()
