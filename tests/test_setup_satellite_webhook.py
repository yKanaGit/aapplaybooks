"""Exercise the real Satellite verification CLI with offline GET responses."""

from contextlib import redirect_stderr, redirect_stdout
import io
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import urlsplit

import requests


ROOT = Path(__file__).resolve().parents[1]


class SatelliteVerifyTests(unittest.TestCase):
    def test_verify_ssh_disables_known_hosts_updates(self):
        module = runpy.run_path(str(ROOT / "setup-satellite-webhook.py"))
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "lightspeed.env"
            config.write_text("BASTION_USER=student\nBASTION_HOST=ansible-1.example.test\n")
            completed = subprocess.CompletedProcess([], 0, stdout="192.0.2.19\n", stderr="")
            with patch.object(subprocess, "run", return_value=completed) as ssh, redirect_stdout(io.StringIO()):
                self.assertEqual(module["get_ansible1_ip"](str(config), "satellite", read_only=True), "192.0.2.19")
        args = ssh.call_args.args[0]
        for option in ("StrictHostKeyChecking=yes", "UpdateHostKeys=no", "CheckHostIP=no"):
            self.assertIn(option, args)

    def test_verify_checks_webhook_headers_and_uses_only_get_requests(self):
        script = ROOT / "setup-satellite-webhook.py"
        module = runpy.run_path(str(script))
        template_name = module["WEBHOOK_TEMPLATE_NAME"]
        webhook_name = module["WEBHOOK_NAME"]
        token = "synthetic-webhook-token"
        template = {
            "id": 27, "name": template_name, "snippet": False, "default": False, "locked": False,
            "template": (ROOT / "webhook-templates/katello-promote-json.erb").read_text(),
            "organizations": [{"id": 12}], "locations": [{"id": 34}],
        }
        webhook = {
            "id": 28, "name": webhook_name, "target_url": "http://192.0.2.19:5000/endpoint",
            "event": module["WEBHOOK_EVENT"], "http_method": "POST", "http_content_type": "application/json",
            "webhook_template": {"id": 27}, "enabled": True, "verify_ssl": True,
        }
        responses = {
            "/katello/api/organizations": {"results": [{"id": 12, "name": "Default Organization"}]},
            "/api/locations": {"results": [{"id": 34, "name": "Default Location"}]},
            "/api/webhook_templates": {"results": [template]},
            "/api/webhook_templates/27": template,
            "/api/webhooks": {"results": [webhook]},
            "/api/webhooks/28": webhook,
        }
        env = {
            "SATELLITE_URL": "https://satellite.example.test", "SATELLITE_USERNAME": "admin",
            "SATELLITE_PASSWORD": "synthetic-password", "WEBHOOK_TOKEN": token,
            "SATELLITE_SSH_HOST": "satellite",
        }

        def read(method, url, **kwargs):
            self.assertEqual(method, "GET")
            response = requests.Response()
            response.status_code = 200
            response._content = json.dumps(responses[urlsplit(url).path]).encode()
            return response

        for matches in (True, False):
            with self.subTest(matches=matches):
                webhook["http_headers"] = json.dumps({"Authorization": f"Bearer {token if matches else 'wrong'}"})
                stdout, stderr = io.StringIO(), io.StringIO()
                routes = module["main"].__globals__
                with (
                    patch.object(sys, "argv", [str(script), "unused.env", "--verify"]),
                    patch.dict("os.environ", env, clear=True),
                    patch.dict(routes, {"get_ansible1_ip": lambda *_args, **_kwargs: "192.0.2.19"}),
                    patch.object(requests.Session, "request", side_effect=read) as request,
                    redirect_stdout(stdout), redirect_stderr(stderr),
                ):
                    if matches:
                        module["main"]()
                        self.assertIn(f"Webhook '{webhook_name}' verified", stdout.getvalue())
                    else:
                        with self.assertRaises(SystemExit) as status:
                            module["main"]()
                        self.assertEqual(status.exception.code, 1)
                        self.assertIn("HTTP headers mismatch", stderr.getvalue())
                    self.assertEqual(request.call_args_list[-1].args, ("GET", "https://satellite.example.test/api/webhooks/28"))
                self.assertNotIn(token, stdout.getvalue() + stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
