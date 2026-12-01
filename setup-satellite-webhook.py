#!/usr/bin/env python3
"""
Satellite Webhook Setup for EDA Integration
Automates Webhook Template and Webhook configuration for Event-Driven Ansible
"""

import argparse
import getpass
import json
import os
import subprocess
import sys
import time
import urllib.parse
from contextlib import redirect_stdout
from pathlib import Path
from typing import Dict, Any, Optional, Tuple

import requests
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

# Disable SSL warnings for self-signed certificates
import urllib3
urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

# Configuration
WEBHOOK_TEMPLATE_NAME = "Katello Promote JSON"
WEBHOOK_NAME = "EDA-Content-View-Promote"
WEBHOOK_EVENT = "actions.katello.content_view.promote_succeeded"
WEBHOOK_EVENT_SUFFIX = ".event.foreman"
WEBHOOK_PORT = "5000"
WEBHOOK_ENDPOINT_PATH = "/endpoint"
DEFAULT_ORG_NAME = "Default Organization"
DEFAULT_LOCATION_NAME = "Default Location"
DEMO_CONTENT_VIEW = "RHEL7-Patch-Demo"


class SatelliteWebhookSetup:
    """Setup Satellite Webhook for EDA integration"""

    def __init__(self, satellite_url: str, username: str, password: str,
                 webhook_token: str, ansible1_ip: str, dry_run: bool = False):
        self.satellite_url = satellite_url.rstrip('/')
        self.username = username
        self.password = password
        self.webhook_token = webhook_token
        self.ansible1_ip = ansible1_ip
        self.dry_run = dry_run

        # Setup session with retry
        self.session = requests.Session()
        retry = Retry(
            total=3,
            backoff_factor=1,
            status_forcelist=[500, 502, 503, 504]
        )
        adapter = HTTPAdapter(max_retries=retry)
        self.session.mount('http://', adapter)
        self.session.mount('https://', adapter)
        self.session.auth = (username, password)
        self.session.verify = False
        self.session.headers.update({'Content-Type': 'application/json'})

    def _api_get(self, endpoint: str) -> Dict[str, Any]:
        """Execute GET request to Satellite API"""
        url = f"{self.satellite_url}{endpoint}"
        try:
            response = self.session.get(url, timeout=30)
            response.raise_for_status()
            return response.json()
        except requests.exceptions.RequestException as e:
            print(f"Error: GET {endpoint} failed: {e}", file=sys.stderr)
            sys.exit(1)
        except json.JSONDecodeError as e:
            print(f"Error: Failed to parse JSON response from {endpoint}: {e}", file=sys.stderr)
            sys.exit(1)

    def _api_post(self, endpoint: str, data: Dict[str, Any]) -> Dict[str, Any]:
        """Execute POST request to Satellite API"""
        if self.dry_run:
            print(f"[DRY-RUN] Would POST to {endpoint}")
            print(f"[DRY-RUN] Data: {self._sanitize_for_log(data)}")
            return {}

        url = f"{self.satellite_url}{endpoint}"
        try:
            response = self.session.post(url, json=data, timeout=30)
            response.raise_for_status()
            return response.json()
        except requests.exceptions.RequestException as e:
            print(f"Error: POST {endpoint} failed: {e}", file=sys.stderr)
            sys.exit(1)
        except json.JSONDecodeError as e:
            print(f"Error: Failed to parse JSON response from {endpoint}: {e}", file=sys.stderr)
            sys.exit(1)

    def _api_put(self, endpoint: str, data: Dict[str, Any]) -> Dict[str, Any]:
        """Execute PUT request to Satellite API"""
        if self.dry_run:
            print(f"[DRY-RUN] Would PUT to {endpoint}")
            print(f"[DRY-RUN] Data: {self._sanitize_for_log(data)}")
            return {}

        url = f"{self.satellite_url}{endpoint}"
        try:
            response = self.session.put(url, json=data, timeout=30)
            response.raise_for_status()
            return response.json()
        except requests.exceptions.RequestException as e:
            print(f"Error: PUT {endpoint} failed: {e}", file=sys.stderr)
            sys.exit(1)
        except json.JSONDecodeError as e:
            print(f"Error: Failed to parse JSON response from {endpoint}: {e}", file=sys.stderr)
            sys.exit(1)

    def _sanitize_for_log(self, data: Dict[str, Any]) -> Dict[str, Any]:
        """Remove sensitive data from log output"""
        sanitized = data.copy()
        if 'webhook' in sanitized and 'http_headers' in sanitized['webhook']:
            sanitized['webhook'] = sanitized['webhook'].copy()
            sanitized['webhook']['http_headers'] = '***REDACTED***'
        return sanitized

    def _normalize_event_name(self, event: str) -> str:
        """Normalize event name for comparison"""
        # Remove .event.foreman suffix if present
        if event.endswith(WEBHOOK_EVENT_SUFFIX):
            return event[:-len(WEBHOOK_EVENT_SUFFIX)]
        return event

    def get_organization_id(self, org_name: str) -> int:
        """Get Organization ID by name"""
        print(f"Fetching Organization ID for '{org_name}'...")
        response = self._api_get(f"/katello/api/organizations?search=name%3D%22{urllib.parse.quote(org_name)}%22")

        results = response.get('results', [])
        if not results:
            print(f"Error: Organization '{org_name}' not found", file=sys.stderr)
            sys.exit(1)
        if len(results) > 1:
            print(f"Error: Multiple organizations found with name '{org_name}'", file=sys.stderr)
            sys.exit(1)

        # Verify exact name match
        if results[0].get('name') != org_name:
            print(f"Error: Organization name mismatch: got '{results[0].get('name')}', expected '{org_name}'", file=sys.stderr)
            sys.exit(1)

        org_id = results[0]['id']
        print(f"  Organization ID: {org_id}")
        return org_id

    def get_location_id(self, location_name: str) -> int:
        """Get Location ID by name"""
        print(f"Fetching Location ID for '{location_name}'...")
        response = self._api_get(f"/api/locations?search=name%3D%22{urllib.parse.quote(location_name)}%22")

        results = response.get('results', [])
        if not results:
            print(f"Error: Location '{location_name}' not found", file=sys.stderr)
            sys.exit(1)
        if len(results) > 1:
            print(f"Error: Multiple locations found with name '{location_name}'", file=sys.stderr)
            sys.exit(1)

        # Verify exact name match
        if results[0].get('name') != location_name:
            print(f"Error: Location name mismatch: got '{results[0].get('name')}', expected '{location_name}'", file=sys.stderr)
            sys.exit(1)

        location_id = results[0]['id']
        print(f"  Location ID: {location_id}")
        return location_id

    def verify_content_view_baseline(self, org_id):
        """Check lifecycle placement and host assignments without submitting tasks."""
        query = urllib.parse.urlencode({
            "search": f'name="{DEMO_CONTENT_VIEW}"', "organization_id": org_id,
        })
        views = self._api_get(f"/katello/api/content_views?{query}").get("results", [])
        if len(views) != 1 or views[0].get("name") != DEMO_CONTENT_VIEW:
            sys.exit(f"Error: expected exactly one {DEMO_CONTENT_VIEW} Content View")
        cv_id = views[0]["id"]
        versions = self._api_get(f"/katello/api/content_views/{cv_id}/content_view_versions").get("results", [])
        environment_versions = {}
        for env in ("RHEL7_Dev", "RHEL7_QA", "RHEL7_Prod"):
            matches = [item["id"] for item in versions if any(
                entry.get("name") == env for entry in item.get("environments", [])
            )]
            if len(matches) != 1:
                sys.exit(f"Error: expected one demo Content View version in {env}")
            environment_versions[env] = matches[0]
        if (environment_versions["RHEL7_QA"] != environment_versions["RHEL7_Prod"]
                or environment_versions["RHEL7_Dev"] == environment_versions["RHEL7_Prod"]):
            sys.exit("Error: QA and Prod must share the pre-demo version and Dev must have a distinct version")
        for host, environment in (("node1.example.com", "RHEL7_QA"), ("node2.example.com", "RHEL7_Prod")):
            search = urllib.parse.urlencode({"search": f'name="{host}"'})
            rows = self._api_get(f"/api/v2/hosts?{search}").get("results", [])
            if len(rows) != 1 or rows[0].get("name") != host:
                sys.exit(f"Error: expected exactly one Satellite host named {host}")
            facet = rows[0].get("content_facet_attributes") or {}
            if ((facet.get("content_view") or {}).get("name") != DEMO_CONTENT_VIEW
                    or (facet.get("lifecycle_environment") or {}).get("name") != environment):
                sys.exit(f"Error: {host} must use {DEMO_CONTENT_VIEW} in {environment}")
        print("Satellite Content View and host assignments verified")

    def get_webhook_template(self, name: str) -> Optional[Dict[str, Any]]:
        """Get Webhook Template by name"""
        response = self._api_get(f"/api/webhook_templates?search=name%3D%22{urllib.parse.quote(name)}%22")

        results = response.get('results', [])
        if not results:
            return None
        if len(results) > 1:
            print(f"Error: Multiple webhook templates found with name '{name}'", file=sys.stderr)
            sys.exit(1)

        # Verify exact name match
        if results[0].get('name') != name:
            print(f"Error: Webhook template name mismatch: got '{results[0].get('name')}', expected '{name}'", file=sys.stderr)
            sys.exit(1)

        # Get full details
        template_id = results[0]['id']
        return self._api_get(f"/api/webhook_templates/{template_id}")

    def create_or_update_webhook_template(self, template_body: str, org_id: int, location_id: int) -> int:
        """Create or update Webhook Template"""
        print(f"Checking Webhook Template '{WEBHOOK_TEMPLATE_NAME}'...")

        existing = self.get_webhook_template(WEBHOOK_TEMPLATE_NAME)

        desired_data = {
            "webhook_template": {
                "name": WEBHOOK_TEMPLATE_NAME,
                "template": template_body,
                "description": "",
                "snippet": False,
                "default": False,
                "locked": False,
                "organization_ids": [org_id],
                "location_ids": [location_id]
            }
        }

        if not existing:
            print(f"  Creating new Webhook Template...")
            result = self._api_post("/api/webhook_templates", desired_data)
            if not self.dry_run:
                template_id = result['id']
                print(f"  ✓ Created Webhook Template (ID: {template_id})")
                return template_id
            else:
                print(f"  [DRY-RUN] Template ID will be assigned after creation")
                return 0

        # Check for differences
        template_id = existing['id']
        needs_update = False

        if existing.get('template', '').strip() != template_body.strip():
            print(f"  Template body differs")
            needs_update = True

        if existing.get('description', '') != desired_data['webhook_template']['description']:
            print(f"  Description differs")
            needs_update = True

        if existing.get('snippet') != desired_data['webhook_template']['snippet']:
            print(f"  Snippet flag differs")
            needs_update = True

        if existing.get('default') != desired_data['webhook_template']['default']:
            print(f"  Default flag differs")
            needs_update = True

        if existing.get('locked') != desired_data['webhook_template']['locked']:
            print(f"  Locked flag differs")
            needs_update = True

        existing_org_ids = sorted([org['id'] for org in existing.get('organizations', [])])
        if existing_org_ids != sorted(desired_data['webhook_template']['organization_ids']):
            print(f"  Organization IDs differ: {existing_org_ids} vs {desired_data['webhook_template']['organization_ids']}")
            needs_update = True

        existing_loc_ids = sorted([loc['id'] for loc in existing.get('locations', [])])
        if existing_loc_ids != sorted(desired_data['webhook_template']['location_ids']):
            print(f"  Location IDs differ: {existing_loc_ids} vs {desired_data['webhook_template']['location_ids']}")
            needs_update = True

        if needs_update:
            print(f"  Updating Webhook Template (ID: {template_id})...")
            self._api_put(f"/api/webhook_templates/{template_id}", desired_data)
            if not self.dry_run:
                print(f"  ✓ Updated Webhook Template")
        else:
            print(f"  ✓ Webhook Template already up to date (ID: {template_id})")

        return template_id

    def get_webhook(self, name: str) -> Optional[Dict[str, Any]]:
        """Get Webhook by name"""
        response = self._api_get(f"/api/webhooks?search=name%3D%22{urllib.parse.quote(name)}%22")

        results = response.get('results', [])
        if not results:
            return None
        if len(results) > 1:
            print(f"Error: Multiple webhooks found with name '{name}'", file=sys.stderr)
            sys.exit(1)

        # Verify exact name match
        if results[0].get('name') != name:
            print(f"Error: Webhook name mismatch: got '{results[0].get('name')}', expected '{name}'", file=sys.stderr)
            sys.exit(1)

        # Get full details
        webhook_id = results[0]['id']
        return self._api_get(f"/api/webhooks/{webhook_id}")

    def create_or_update_webhook(self, template_id: int) -> int:
        """Create or update Webhook"""
        print(f"Checking Webhook '{WEBHOOK_NAME}'...")

        existing = self.get_webhook(WEBHOOK_NAME)

        target_url = f"http://{self.ansible1_ip}:{WEBHOOK_PORT}{WEBHOOK_ENDPOINT_PATH}"
        http_headers = json.dumps({"Authorization": f"Bearer {self.webhook_token}"})

        desired_data = {
            "webhook": {
                "name": WEBHOOK_NAME,
                "target_url": target_url,
                "event": WEBHOOK_EVENT,
                "http_method": "POST",
                "http_content_type": "application/json",
                "webhook_template_id": str(template_id),
                "http_headers": http_headers,
                "enabled": True,
                "verify_ssl": True
            }
        }

        if not existing:
            print(f"  Creating new Webhook...")
            result = self._api_post("/api/webhooks", desired_data)
            if not self.dry_run:
                webhook_id = result['id']
                print(f"  ✓ Created Webhook (ID: {webhook_id})")
                return webhook_id
            else:
                print(f"  [DRY-RUN] Webhook ID will be assigned after creation")
                return 0

        # Check for differences
        webhook_id = existing['id']
        needs_update = False

        if existing.get('target_url') != target_url:
            print(f"  Target URL differs: {existing.get('target_url')} vs {target_url}")
            needs_update = True

        # Normalize event names for comparison
        existing_event = self._normalize_event_name(existing.get('event', ''))
        desired_event = self._normalize_event_name(WEBHOOK_EVENT)
        if existing_event != desired_event:
            print(f"  Event differs: {existing_event} vs {desired_event}")
            needs_update = True

        if existing.get('http_method') != 'POST':
            print(f"  HTTP method differs")
            needs_update = True

        if existing.get('http_content_type') != 'application/json':
            print(f"  Content type differs")
            needs_update = True

        if str(existing.get('webhook_template', {}).get('id', '')) != str(template_id):
            print(f"  Template ID differs: {existing.get('webhook_template', {}).get('id')} vs {template_id}")
            needs_update = True

        # Compare HTTP headers (parse both as JSON to ignore formatting)
        try:
            existing_headers = json.loads(existing.get('http_headers', '{}'))
            desired_headers = json.loads(http_headers)
            # Compare actual header values, but don't log token
            if existing_headers != desired_headers:
                print(f"  HTTP headers differ")
                needs_update = True
        except (json.JSONDecodeError, TypeError):
            print(f"  HTTP headers format differs")
            needs_update = True

        if existing.get('enabled') != True:
            print(f"  Enabled state differs")
            needs_update = True

        if existing.get('verify_ssl') != True:
            print(f"  SSL verification differs")
            needs_update = True

        if needs_update:
            print(f"  Updating Webhook (ID: {webhook_id})...")
            self._api_put(f"/api/webhooks/{webhook_id}", desired_data)
            if not self.dry_run:
                print(f"  ✓ Updated Webhook")
        else:
            print(f"  ✓ Webhook already up to date (ID: {webhook_id})")

        return webhook_id

    def verify_webhook_template_config(self, template_id: int, expected_body: str,
                                       expected_org_id: int, expected_location_id: int):
        """Verify Webhook Template configuration matches expected values"""
        template = self._api_get(f"/api/webhook_templates/{template_id}")

        errors = []

        if template.get('name') != WEBHOOK_TEMPLATE_NAME:
            errors.append(f"Name mismatch: got '{template.get('name')}', expected '{WEBHOOK_TEMPLATE_NAME}'")

        if template.get('template', '').strip() != expected_body.strip():
            errors.append(f"Template body mismatch")

        if template.get('description', '') != "":
            errors.append(f"Description mismatch: got '{template.get('description')}', expected ''")

        if template.get('snippet') != False:
            errors.append(f"Snippet flag mismatch")

        if template.get('default') != False:
            errors.append(f"Default flag mismatch")

        if template.get('locked') != False:
            errors.append(f"Locked flag mismatch")

        existing_org_ids = sorted([org['id'] for org in template.get('organizations', [])])
        if existing_org_ids != sorted([expected_org_id]):
            errors.append(f"Organization IDs mismatch: got {existing_org_ids}, expected [{expected_org_id}]")

        existing_loc_ids = sorted([loc['id'] for loc in template.get('locations', [])])
        if existing_loc_ids != sorted([expected_location_id]):
            errors.append(f"Location IDs mismatch: got {existing_loc_ids}, expected [{expected_location_id}]")

        if errors:
            print(f"Error: Webhook Template verification failed:", file=sys.stderr)
            for error in errors:
                print(f"  - {error}", file=sys.stderr)
            sys.exit(1)

        print(f"  ✓ Webhook Template '{WEBHOOK_TEMPLATE_NAME}' verified")

    def verify_webhook_config(self, webhook_id: int, expected_target_url: str,
                             expected_template_id: int, expected_http_headers: str):
        """Verify Webhook configuration matches expected values"""
        webhook = self._api_get(f"/api/webhooks/{webhook_id}")

        errors = []

        if webhook.get('name') != WEBHOOK_NAME:
            errors.append(f"Name mismatch: got '{webhook.get('name')}', expected '{WEBHOOK_NAME}'")

        if webhook.get('target_url') != expected_target_url:
            errors.append(f"Target URL mismatch: got '{webhook.get('target_url')}', expected '{expected_target_url}'")

        # Normalize event names for comparison
        existing_event = self._normalize_event_name(webhook.get('event', ''))
        expected_event = self._normalize_event_name(WEBHOOK_EVENT)
        if existing_event != expected_event:
            errors.append(f"Event mismatch: got '{existing_event}', expected '{expected_event}'")

        if webhook.get('http_method') != 'POST':
            errors.append(f"HTTP method mismatch")

        if webhook.get('http_content_type') != 'application/json':
            errors.append(f"Content type mismatch")

        if str(webhook.get('webhook_template', {}).get('id', '')) != str(expected_template_id):
            errors.append(f"Template ID mismatch")

        # Compare HTTP headers
        try:
            existing_headers = json.loads(webhook.get('http_headers', '{}'))
            expected_headers = json.loads(expected_http_headers)
            if existing_headers != expected_headers:
                errors.append(f"HTTP headers mismatch")
        except (json.JSONDecodeError, TypeError):
            errors.append(f"HTTP headers format invalid")

        if webhook.get('enabled') != True:
            errors.append(f"Enabled state mismatch")

        if webhook.get('verify_ssl') != True:
            errors.append(f"SSL verification mismatch")

        if errors:
            print(f"Error: Webhook verification failed:", file=sys.stderr)
            for error in errors:
                print(f"  - {error}", file=sys.stderr)
            sys.exit(1)

        print(f"  ✓ Webhook '{WEBHOOK_NAME}' verified")
        print(f"    Target URL: {webhook.get('target_url')}")
        print(f"    Event: {webhook.get('event')}")
        print(f"    Enabled: {webhook.get('enabled')}")

    def verify_configuration(self, template_id: int, webhook_id: int,
                           template_body: str, org_id: int, location_id: int):
        """Verify Webhook Template and Webhook configuration"""
        print("\nVerifying configuration...")

        # Verify Webhook Template
        self.verify_webhook_template_config(template_id, template_body, org_id, location_id)

        # Verify Webhook
        target_url = f"http://{self.ansible1_ip}:{WEBHOOK_PORT}{WEBHOOK_ENDPOINT_PATH}"
        http_headers = json.dumps({"Authorization": f"Bearer {self.webhook_token}"})
        self.verify_webhook_config(webhook_id, target_url, template_id, http_headers)


def get_ansible1_ip(config_file: str, satellite_host: str, *, read_only: bool = False) -> str:
    """Get ansible-1 internal IP address using routing information"""
    print("Detecting ansible-1 internal IP address...")

    # Load configuration
    if not os.path.exists(config_file):
        print(f"Error: Configuration file not found: {config_file}", file=sys.stderr)
        sys.exit(1)

    # Source the config file and extract BASTION_* variables
    env_vars = {}
    try:
        with open(config_file, 'r') as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith('#') and '=' in line:
                    key, value = line.split('=', 1)
                    # Remove quotes
                    value = value.strip().strip('"').strip("'")
                    env_vars[key] = value
    except Exception as e:
        print(f"Error: Failed to read config file: {e}", file=sys.stderr)
        sys.exit(1)

    bastion_user = env_vars.get('BASTION_USER')
    bastion_host = env_vars.get('BASTION_HOST')
    bastion_port = env_vars.get('BASTION_PORT', '22')

    if not bastion_user or not bastion_host:
        print(f"Error: BASTION_USER or BASTION_HOST not found in {config_file}", file=sys.stderr)
        sys.exit(1)

    # Get internal IP via SSH (same method as setup-eda-rulebook.sh)
    ssh_command = [
        'ssh',
        '-p', bastion_port,
        '-o', 'BatchMode=yes',
        '-o', 'LogLevel=ERROR',
        f"{bastion_user}@{bastion_host}",
        f"ip -4 route get $(getent ahostsv4 {satellite_host} | awk 'NR==1 {{print $1}}') 2>/dev/null | grep -oP 'src \\K[\\d.]+'"
    ]
    if read_only:
        ssh_command[1:1] = [
            "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no", "-o", "CheckHostIP=no", "-o", "ControlPath=none",
        ]

    try:
        result = subprocess.run(ssh_command, capture_output=True, text=True, timeout=30)
        if result.returncode != 0:
            print(f"Error: Failed to get ansible-1 IP address", file=sys.stderr)
            print(f"SSH command failed: {result.stderr}", file=sys.stderr)
            sys.exit(1)

        ip_address = result.stdout.strip()
        if not ip_address:
            print(f"Error: Empty IP address returned", file=sys.stderr)
            sys.exit(1)

        # Validate IPv4 address format
        import re
        ipv4_pattern = r'^(\d{1,3}\.){3}\d{1,3}$'
        if not re.match(ipv4_pattern, ip_address):
            print(f"Error: Invalid IPv4 address format: {ip_address}", file=sys.stderr)
            sys.exit(1)

        # Validate each octet is 0-255
        octets = ip_address.split('.')
        if not all(0 <= int(octet) <= 255 for octet in octets):
            print(f"Error: Invalid IPv4 address (octet out of range): {ip_address}", file=sys.stderr)
            sys.exit(1)

        print(f"  ansible-1 IP: {ip_address}")
        return ip_address

    except subprocess.TimeoutExpired:
        print(f"Error: SSH command timed out", file=sys.stderr)
        sys.exit(1)
    except Exception as e:
        print(f"Error: Failed to execute SSH command: {e}", file=sys.stderr)
        sys.exit(1)


def load_webhook_template(template_file: str) -> str:
    """Load Webhook Template ERB content from file"""
    if not os.path.exists(template_file):
        print(f"Error: Webhook template file not found: {template_file}", file=sys.stderr)
        sys.exit(1)

    try:
        with open(template_file, 'r') as f:
            return f.read()
    except Exception as e:
        print(f"Error: Failed to read template file: {e}", file=sys.stderr)
        sys.exit(1)


def main():
    parser = argparse.ArgumentParser(
        description='Setup Satellite Webhook for EDA integration',
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  # Setup with environment variables
  export SATELLITE_URL='https://satellite.example.com'
  export SATELLITE_USERNAME='admin'
  export SATELLITE_PASSWORD='password'
  export WEBHOOK_TOKEN='your-webhook-token'
  %(prog)s lightspeed.env

  # Dry-run mode
  %(prog)s lightspeed.env --dry-run

Environment Variables:
  SATELLITE_URL       Satellite URL (required)
  SATELLITE_USERNAME  Satellite admin username (required)
  SATELLITE_PASSWORD  Satellite admin password (required)
  WEBHOOK_TOKEN       Webhook Bearer token (required)
"""
    )

    parser.add_argument(
        'config',
        help='Configuration file (lightspeed.env)'
    )
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument(
        '--dry-run',
        action='store_true',
        help='Show what would be done without making changes'
    )
    modes.add_argument("--lookup", action="store_true", help="Print Satellite organization and location IDs.")
    modes.add_argument("--verify-baseline", action="store_true", help="Read-only demo Content View baseline check.")
    modes.add_argument("--verify", action="store_true", help="Read-only Webhook configuration check.")

    args = parser.parse_args()

    # Get credentials from environment or interactive input
    satellite_url = os.getenv('SATELLITE_URL')
    satellite_username = os.getenv('SATELLITE_USERNAME')
    satellite_password = os.getenv('SATELLITE_PASSWORD')
    webhook_token = os.getenv('WEBHOOK_TOKEN')

    if not satellite_url:
        satellite_url = input('Satellite URL (e.g., https://satellite.example.com): ').strip()
    if not satellite_username:
        satellite_username = input('Satellite username: ').strip()
    if not satellite_password:
        satellite_password = getpass.getpass('Satellite password: ')
    if not webhook_token and not (args.lookup or args.verify_baseline):
        webhook_token = getpass.getpass('Webhook Bearer token: ')

    if not all([satellite_url, satellite_username, satellite_password]) or (
        not webhook_token and not (args.lookup or args.verify_baseline)
    ):
        print("Error: All credentials are required", file=sys.stderr)
        sys.exit(1)

    if args.lookup or args.verify_baseline:
        setup = SatelliteWebhookSetup(satellite_url, satellite_username, satellite_password, "", "", dry_run=True)
        if args.lookup:
            with redirect_stdout(sys.stderr):
                org_id = setup.get_organization_id(DEFAULT_ORG_NAME)
                location_id = setup.get_location_id(DEFAULT_LOCATION_NAME)
            print(f"{org_id} {location_id}")
        else:
            setup.verify_content_view_baseline(setup.get_organization_id(DEFAULT_ORG_NAME))
        return

    # Resolve the route to the internal Satellite host from the Bastion.
    satellite_host = os.getenv("SATELLITE_SSH_HOST") or urllib.parse.urlsplit(satellite_url).hostname
    if (not satellite_host or not satellite_host[0].isalnum()
            or not all(c.isascii() and (c.isalnum() or c in ".-") for c in satellite_host)):
        sys.exit("Error: Invalid Satellite hostname")

    # Get ansible-1 internal IP
    ansible1_ip = get_ansible1_ip(args.config, satellite_host, read_only=args.verify)

    # Load Webhook Template
    script_dir = Path(__file__).parent
    template_file = script_dir / 'webhook-templates' / 'katello-promote-json.erb'
    template_body = load_webhook_template(str(template_file))

    print("\n=== Satellite Webhook Setup ===")
    print(f"Satellite URL: {satellite_url}")
    print(f"Webhook Target: http://{ansible1_ip}:{WEBHOOK_PORT}{WEBHOOK_ENDPOINT_PATH}")
    if args.dry_run:
        print("⚠️  DRY-RUN MODE: No changes will be made")
    print()

    # Setup Satellite Webhook
    setup = SatelliteWebhookSetup(
        satellite_url=satellite_url,
        username=satellite_username,
        password=satellite_password,
        webhook_token=webhook_token,
        ansible1_ip=ansible1_ip,
        dry_run=args.dry_run or args.verify
    )

    # Get Organization and Location IDs
    org_id = setup.get_organization_id(DEFAULT_ORG_NAME)
    location_id = setup.get_location_id(DEFAULT_LOCATION_NAME)

    if args.verify:
        template = setup.get_webhook_template(WEBHOOK_TEMPLATE_NAME)
        webhook = setup.get_webhook(WEBHOOK_NAME)
        if not template or not webhook:
            sys.exit("Error: Satellite Webhook or template is missing")
        setup.verify_configuration(template["id"], webhook["id"], template_body, org_id, location_id)
        return

    # Create or update Webhook Template
    template_id = setup.create_or_update_webhook_template(template_body, org_id, location_id)

    # Create or update Webhook
    webhook_id = setup.create_or_update_webhook(template_id)

    # Verify configuration
    if not args.dry_run:
        setup.verify_configuration(template_id, webhook_id, template_body, org_id, location_id)

    print("\n✅ Satellite Webhook setup completed")
    if not args.dry_run:
        print("\nConfiguration:")
        print(f"  Webhook Template: {WEBHOOK_TEMPLATE_NAME} (ID: {template_id})")
        print(f"  Webhook: {WEBHOOK_NAME} (ID: {webhook_id})")
        print(f"  Target URL: http://{ansible1_ip}:{WEBHOOK_PORT}{WEBHOOK_ENDPOINT_PATH}")
        print(f"  Event: {WEBHOOK_EVENT}")


if __name__ == '__main__':
    main()
