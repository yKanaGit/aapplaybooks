#!/usr/bin/env python3
"""Setup AAP resources for Content View Promotion.

This script creates Job Template and Survey for Satellite Content View promotion via AAP GUI.

Usage:
    ./setup-content-view-promote.py [--dry-run]
    ./setup-content-view-promote.py --help

Prerequisites:
    - AAP_URL environment variable
    - AAP_TOKEN environment variable (OAuth access token)
    - Existing resources:
      - Organization: Default
      - Project: RHEL-Patch-Demo (must be synced)
      - Inventory: Workshop Inventory
      - Execution Environment: Default execution environment
      - Credentials: Satellite Lightspeed API
"""

from __future__ import annotations

import argparse
import json
import os
import re
import ssl
import sys
from dataclasses import dataclass
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, HTTPSHandler, Request, build_opener

import yaml

# Constants
TIMEOUT = 30
GATEWAY_API_ROOT = "/api/controller/v2/"
LEGACY_API_ROOT = "/api/v2/"

HERE = Path(__file__).parent.resolve()


class SetupError(Exception):
    """Setup error."""


class HTTPStatusError(SetupError):
    """HTTP status error with code."""

    def __init__(self, label, status):
        super().__init__(f"{label} — HTTP {status}")
        self.status = status


class NoRedirect(HTTPRedirectHandler):
    """HTTP handler that prevents redirects."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise HTTPError(req.full_url, code, msg, headers, fp)


def https_opener():
    """Create HTTPS opener with no redirects."""
    return build_opener(NoRedirect(), HTTPSHandler(context=ssl.create_default_context()))


def request(opener, url, label, *, token=None, payload=None, method=None):
    """Make HTTP request to AAP REST API."""
    headers = {"Accept": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    data = None
    if payload is not None:
        data = json.dumps(payload).encode()
        headers["Content-Type"] = "application/json"
    try:
        with opener.open(Request(url, data=data, headers=headers, method=method), timeout=TIMEOUT) as response:
            return response.read(4 * 1024 * 1024 + 1)
    except HTTPError as error:
        raise HTTPStatusError(label, error.code) from None
    except (OSError, URLError, ValueError):
        raise SetupError(f"{label} — HTTPS connection failed") from None


class Controller:
    """AAP Controller API client."""

    def __init__(self, origin, token):
        self.origin = origin
        self.token = token
        self.opener = https_opener()
        self.api_root = None
        self.write_enabled = False

    def call(self, path, label, *, params=None, payload=None, method=None):
        """Call AAP API endpoint."""
        if payload is not None and not self.write_enabled:
            raise SetupError("Write operation not allowed in dry-run mode")
        if self.api_root is None:
            raise SetupError("Controller API not connected. Call connect() first.")
        query = "?" + urlencode(params) if params else ""
        return self._json(self.api_root + path + query, label, token=self.token, payload=payload, method=method)

    def _json(self, path, label, *, token=None, payload=None, method=None):
        """Make JSON API request."""
        body = request(self.opener, self.origin + path, label, token=token, payload=payload, method=method)
        try:
            return json.loads(body) if body else {}
        except (ValueError, UnicodeError):
            raise SetupError(f"{label} — Invalid JSON response") from None

    def connect(self):
        """Connect to Controller API and verify authentication."""
        for root, minors in ((GATEWAY_API_ROOT, "[67]"), (LEGACY_API_ROOT, "5")):
            try:
                ping = self._json(root + "ping/", f"Controller API ping ({root}ping/)")
            except HTTPStatusError as error:
                if error.status == 404:
                    continue
                raise
            version = ping.get("version", "") if isinstance(ping, dict) else ""
            match = re.fullmatch(
                rf"(4\.{minors}\.\d+)(?:[-.+][a-zA-Z0-9.-]+)?",
                version if isinstance(version, str) else "",
            )
            if match is None:
                raise SetupError(f"Unsupported Controller version ({root}). Requires AAP 2.4-2.6.")
            user = self._json(root + "me/", f"AAP OAuth auth ({root}me/)", token=self.token)
            if not isinstance(user, dict) or not isinstance(user.get("results"), list) or not user["results"]:
                raise SetupError("AAP API authentication failed. Check OAuth access token.")
            self.api_root = root
            print(f"✓ Connected to Controller {match[1]} ({root})")
            return
        raise SetupError("Controller API not found (Gateway and legacy ping both returned 404)")

    def rows(self, path, label, **filters):
        """Fetch paginated list of resources."""
        results = []
        for page in range(1, 101):
            result = self.call(path, label, params={**filters, "page_size": 100, "page": page})
            if not isinstance(result, dict) or not isinstance(result.get("results"), list):
                raise SetupError(f"{label} — Invalid list response")
            results.extend(result["results"])
            if not result.get("next"):
                return results
        raise SetupError(f"{label} — List exceeds page limit")

    def find(self, collection, label, **identity):
        """Find a single resource by identity fields."""
        rows = self.rows(collection + "/", label, **identity)
        if len(rows) > 1:
            raise SetupError(f"{label} — Multiple resources found with same criteria")
        return rows[0] if rows else None

    def create(self, path, label, payload):
        """Create a new resource (POST)."""
        return self.call(path, label, payload=payload)

    def update(self, path, label, payload):
        """Update existing resource (PATCH)."""
        return self.call(path, label, payload=payload, method="PATCH")


def load_yaml_file(path):
    """Load YAML file."""
    try:
        with path.open() as f:
            return yaml.safe_load(f)
    except (OSError, yaml.YAMLError) as e:
        raise SetupError(f"Failed to load {path}: {e}") from None


def setup_job_template(controller, dry_run):
    """Setup Job Template."""
    print("\n📋 Job Template")
    print("=" * 60)

    # Load template definition
    template_file = HERE / "aap-resources" / "job-templates" / "rhel-content-view-promote.yml"
    template_def = load_yaml_file(template_file)
    template_name = template_def["name"]

    # Find required resources
    org = controller.find("organizations", f"Organization: {template_def['organization']}",
                         name=template_def["organization"])
    if not org:
        raise SetupError(f"Organization '{template_def['organization']}' not found")

    inventory = controller.find("inventories", f"Inventory: {template_def['inventory']}",
                               name=template_def["inventory"])
    if not inventory:
        raise SetupError(f"Inventory '{template_def['inventory']}' not found")

    project = controller.find("projects", f"Project: {template_def['project']}",
                             name=template_def["project"])
    if not project:
        raise SetupError(f"Project '{template_def['project']}' not found")

    # Verify project is synced
    if project.get("summary_fields", {}).get("last_job", {}).get("status") != "successful":
        print(f"  ⚠️  Project '{template_def['project']}' may not be synced. Last sync status: {project.get('summary_fields', {}).get('last_job', {}).get('status', 'unknown')}")
        print(f"     Please sync the project before using the Job Template")

    ee = controller.find("execution_environments", f"Execution Environment: {template_def['execution_environment']}",
                        name=template_def["execution_environment"])
    if not ee:
        raise SetupError(f"Execution Environment '{template_def['execution_environment']}' not found")

    # Find credentials
    credentials = []
    missing_credentials = []
    for cred_name in template_def.get("credentials", []):
        cred = controller.find("credentials", f"Credential: {cred_name}", name=cred_name)
        if not cred:
            missing_credentials.append(cred_name)
        else:
            credentials.append(cred)

    # Fail if required credentials don't exist
    if missing_credentials:
        raise SetupError(f"Required credentials not found: {', '.join(missing_credentials)}")

    # Check if template exists
    existing_template = controller.find("job_templates", f"Job Template: {template_name}", name=template_name)

    if existing_template:
        template_id = existing_template["id"]
        needs_update = False
        updates = []

        # Get full template details
        if not dry_run:
            template_detail = controller.call(f"job_templates/{template_id}/", f"Get {template_name} details")
        else:
            template_detail = existing_template

        # Check extra_vars
        desired_extra_vars = template_def.get("extra_vars", {})
        existing_extra_vars = yaml.safe_load(template_detail.get("extra_vars", "{}") or "{}")

        # Remove old fixed version if present
        if "content_view_version" in existing_extra_vars:
            updates.append("Remove fixed content_view_version")
            needs_update = True

        # Check if source_lifecycle_environment is missing
        if "source_lifecycle_environment" not in existing_extra_vars:
            updates.append("Add source_lifecycle_environment")
            needs_update = True

        # Verify and add missing credentials
        existing_creds = template_detail.get("summary_fields", {}).get("credentials", [])

        # Handle both integer ID array and dictionary array formats
        if existing_creds:
            if isinstance(existing_creds[0], int):
                existing_cred_ids = set(existing_creds)
            else:
                existing_cred_ids = {c["id"] for c in existing_creds}
        else:
            existing_cred_ids = set()

        missing_cred_assocs = [c for c in credentials if c["id"] not in existing_cred_ids]

        if missing_cred_assocs:
            updates.append(f"Add credentials: {', '.join(c['name'] for c in missing_cred_assocs)}")
            needs_update = True

        # Check survey
        survey_spec = template_def.get("survey_spec")
        survey_needs_update = False

        if survey_spec and template_def.get("survey_enabled"):
            if not dry_run:
                existing_survey = controller.call(f"job_templates/{template_id}/survey_spec/",
                                                 f"Check survey for {template_name}")
                existing_survey_spec = existing_survey.get("spec", [])
            else:
                existing_survey_spec = []

            # Check if survey structure differs
            desired_survey_spec = survey_spec.get("spec", [])
            if len(existing_survey_spec) != len(desired_survey_spec):
                updates.append(f"Update survey ({len(existing_survey_spec)} -> {len(desired_survey_spec)} questions)")
                survey_needs_update = True
            elif existing_survey_spec:
                # Check if question names match
                existing_vars = {q.get("variable") for q in existing_survey_spec}
                desired_vars = {q.get("variable") for q in desired_survey_spec}
                if existing_vars != desired_vars:
                    updates.append(f"Update survey variables: {existing_vars} -> {desired_vars}")
                    survey_needs_update = True

        # Perform updates
        survey_needs_enable = bool(survey_spec and template_def.get("survey_enabled")
                                   and not template_detail.get("survey_enabled"))
        if needs_update or survey_needs_update or survey_needs_enable:
            if dry_run:
                print(f"  [UPDATE] {template_name} (exists, ID: {template_id})")
                for update in updates:
                    print(f"    - {update}")
                if survey_needs_update:
                    print(f"    - Update survey spec")
            else:
                print(f"  ✓ {template_name} (exists, ID: {template_id})")

                # Update extra_vars
                if any("content_view_version" in u or "source_lifecycle_environment" in u for u in updates):
                    controller.update(f"job_templates/{template_id}/",
                                    f"Update extra_vars for {template_name}",
                                    {"extra_vars": yaml.dump(desired_extra_vars)})
                    print(f"    ✅ Updated extra_vars")

                # Add missing credentials
                for cred in missing_cred_assocs:
                    controller.create(f"job_templates/{template_id}/credentials/",
                                     f"Associate credential {cred['name']} to {template_name}",
                                     {"id": cred["id"]})
                    print(f"    ✅ Associated credential: {cred['name']}")

                # Update survey
                if survey_needs_update:
                    controller.create(f"job_templates/{template_id}/survey_spec/",
                                     f"Update survey for {template_name}",
                                     survey_spec)
                    print(f"    ✅ Updated survey ({len(survey_spec.get('spec', []))} questions)")

                # Ensure survey_enabled is true
                if survey_spec and template_def.get("survey_enabled") and not template_detail.get("survey_enabled"):
                    controller.update(f"job_templates/{template_id}/",
                                    f"Enable survey for {template_name}",
                                    {"survey_enabled": True})
                    print(f"    ✅ Enabled survey")

            return {"created": [], "updated": [template_name], "skipped": []}
        else:
            if dry_run:
                print(f"  [SKIP] {template_name} (exists, ID: {template_id}, no changes needed)")
            else:
                print(f"  ✓ {template_name} (exists, ID: {template_id}, no changes needed)")
            return {"created": [], "updated": [], "skipped": [template_name]}

    # Create template
    if dry_run:
        print(f"  [CREATE] {template_name}")
        print(f"    Organization: {template_def['organization']}")
        print(f"    Inventory: {template_def['inventory']}")
        print(f"    Project: {template_def['project']}")
        print(f"    Playbook: {template_def['playbook']}")
        print(f"    Credentials: {', '.join(c['name'] for c in credentials)}")
        if template_def.get("survey_enabled"):
            print(f"    Survey: {len(template_def.get('survey_spec', {}).get('spec', []))} questions")
        return {"created": [template_name], "updated": [], "skipped": []}

    payload = {
        "name": template_name,
        "organization": org["id"],
        "job_type": template_def.get("job_type", "run"),
        "inventory": inventory["id"],
        "project": project["id"],
        "playbook": template_def["playbook"],
        "execution_environment": ee["id"],
        "ask_variables_on_launch": template_def.get("ask_variables_on_launch", False),
        "extra_vars": yaml.dump(template_def.get("extra_vars", {})),
        "become_enabled": template_def.get("become_enabled", False),
        "limit": template_def.get("limit", ""),
    }

    result = controller.create("job_templates/", f"Create Job Template: {template_name}", payload)
    template_id = result["id"]
    print(f"  ✅ Created {template_name} (ID: {template_id})")

    # Associate credentials
    for cred in credentials:
        controller.create(f"job_templates/{template_id}/credentials/",
                         f"Associate credential to {template_name}",
                         {"id": cred["id"]})

    print(f"  ✅ Associated {len(credentials)} credentials")

    # Setup survey
    survey_spec = template_def.get("survey_spec")
    if survey_spec and template_def.get("survey_enabled"):
        controller.create(f"job_templates/{template_id}/survey_spec/",
                         f"Create survey for {template_name}",
                         survey_spec)
        print(f"  ✅ Created survey with {len(survey_spec.get('spec', []))} questions")

        controller.update(f"job_templates/{template_id}/",
                        f"Enable survey for {template_name}",
                        {"survey_enabled": True})
        print(f"  ✅ Enabled survey")

    return {"created": [template_name], "updated": [], "skipped": []}


def main():
    """Main entry point."""
    parser = argparse.ArgumentParser(
        description="Setup AAP resources for Content View Promotion",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  # Dry-run mode (no changes)
  ./setup-content-view-promote.py --dry-run

  # Create resources
  ./setup-content-view-promote.py

Environment Variables:
  AAP_URL                      AAP base URL (required)
  AAP_TOKEN                    OAuth access token (required)

Prerequisites:
  - Organization: Default
  - Project: RHEL-Patch-Demo (must be synced)
  - Inventory: Workshop Inventory
  - Execution Environment: Default execution environment
  - Credentials: Satellite Lightspeed API
"""
    )
    parser.add_argument("--dry-run", action="store_true",
                       help="Check configuration without making changes")
    args = parser.parse_args()

    # Get AAP connection info
    aap_url = os.environ.get("AAP_URL", "").strip()
    aap_token = os.environ.get("AAP_TOKEN", "").strip()

    if not aap_url:
        print("Error: AAP_URL environment variable is required", file=sys.stderr)
        return 1

    if not aap_token:
        print("Error: AAP_TOKEN environment variable is required", file=sys.stderr)
        print("Generate token at: AAP UI > Access > Users > <your-user> > Tokens", file=sys.stderr)
        return 1

    print("=" * 60)
    print("AAP Content View Promotion Setup")
    print("=" * 60)
    print(f"AAP URL: {aap_url}")
    print(f"Mode: {'DRY-RUN (no changes)' if args.dry_run else 'CREATE/UPDATE resources'}")
    print("=" * 60)

    try:
        # Connect to Controller
        controller = Controller(aap_url, aap_token)
        controller.connect()

        if not args.dry_run:
            controller.write_enabled = True
            print("\n⚠️  Write mode enabled. Resources will be created/updated.")
        else:
            print("\n✓ Dry-run mode. No changes will be made.")

        # Setup resources
        template_result = setup_job_template(controller, args.dry_run)

        # Summary
        print("\n" + "=" * 60)
        print("Summary")
        print("=" * 60)

        total_created = len(template_result["created"])
        total_updated = len(template_result["updated"])
        total_skipped = len(template_result["skipped"])

        if args.dry_run:
            print(f"Would create: {total_created} resources")
            print(f"Would update: {total_updated} resources")
            print(f"Already exist: {total_skipped} resources")
            print("\nRun without --dry-run to apply changes")
        else:
            print(f"Created: {total_created} resources")
            print(f"Updated: {total_updated} resources")
            print(f"Skipped: {total_skipped} resources (already exist)")

        print("\n✅ Setup completed successfully")
        return 0

    except SetupError as e:
        print(f"\n❌ Error: {e}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("\n\n⚠️  Setup cancelled by user", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
