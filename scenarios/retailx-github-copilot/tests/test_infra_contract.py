import json
import pathlib
import shutil
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class InfrastructureContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        executable = shutil.which("bicep")
        if not executable:
            raise unittest.SkipTest("Bicep CLI is unavailable")
        result = subprocess.run(
            [executable, "build", str(ROOT / "infra" / "main.bicep"), "--stdout"],
            check=True,
            capture_output=True,
            text=True,
            timeout=60,
        )
        cls.template = json.loads(result.stdout)
        cls.resources = {
            resource["type"]: resource for resource in cls.template["resources"]
        }

    def test_application_uses_isolated_routes_and_https(self):
        app = self.resources["Microsoft.App/containerApps"]
        configuration = app["properties"]["configuration"]
        self.assertFalse(configuration["ingress"]["allowInsecure"])
        container = app["properties"]["template"]["containers"][0]
        self.assertEqual(
            {entry["name"] for entry in container["env"]},
            {"PRICE_ROUTE_BE", "PRICE_ROUTE_NL"},
        )
        self.assertTrue(
            all(probe["httpGet"]["path"] == "/healthz" for probe in container["probes"])
        )
        self.assertEqual(
            self.template["parameters"]["stage"]["allowedValues"], ["prod", "test"]
        )

    def test_alert_is_disabled_until_telemetry_is_proven(self):
        alert = self.resources["Microsoft.Insights/scheduledQueryRules"]
        self.assertFalse(alert["properties"]["enabled"])
        self.assertNotIn("actions", alert["properties"])
        self.assertIn("duration_ms", alert["properties"]["criteria"]["allOf"][0]["query"])

    def test_no_agent_role_or_automatic_repair(self):
        self.assertNotIn("Microsoft.App/agents", self.resources)
        self.assertNotIn("Microsoft.Authorization/roleAssignments", self.resources)
        self.assertNotIn("Microsoft.App/jobs", self.resources)


if __name__ == "__main__":
    unittest.main()
