#!/usr/bin/env python3
"""Setup AAP resources for EDA-triggered Patch Workflow.

This script creates Job Templates and Workflow for automated security patching.

Usage:
    ./setup-eda-patch-workflow.py [--dry-run]
    ./setup-eda-patch-workflow.py --help

Prerequisites:
    - AAP_URL environment variable
    - AAP_TOKEN environment variable (OAuth access token)
    - Existing resources:
      - Organization: Default
      - Project: RHEL-Patch-Demo (must be synced)
      - Inventory: Workshop Inventory
      - Execution Environment: Default execution environment
      - Credentials: Workshop Credential, Satellite Lightspeed API, Slack Incoming Webhook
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


def setup_job_templates(controller, dry_run):
    """Setup Job Templates."""
    print("\n📋 Job Templates")
    print("=" * 60)

    # Load template definitions
    template_files = [
        HERE / "aap-resources" / "job-templates" / "rhel-eda-patch-check.yml",
        HERE / "aap-resources" / "job-templates" / "rhel-eda-patch-apply.yml",
        HERE / "aap-resources" / "job-templates" / "rhel-eda-patch-verify.yml",
        HERE / "aap-resources" / "job-templates" / "rhel-eda-patch-notify.yml",
    ]

    created = []
    updated = []
    skipped = []

    for template_file in template_files:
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
            print(f"     Please sync the project before creating workflow")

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
            # Verify and add missing credentials
            existing_creds = existing_template.get("summary_fields", {}).get("credentials", [])

            # Handle both integer ID array and dictionary array formats
            if existing_creds:
                if isinstance(existing_creds[0], int):
                    # Integer ID format: [1, 2, 3]
                    existing_cred_ids = set(existing_creds)
                else:
                    # Dictionary format: [{"id": 1, ...}, {"id": 2, ...}]
                    existing_cred_ids = {c["id"] for c in existing_creds}
            else:
                existing_cred_ids = set()

            missing_cred_assocs = [c for c in credentials if c["id"] not in existing_cred_ids]

            if missing_cred_assocs:
                if dry_run:
                    print(f"  [UPDATE] {template_name} (exists, ID: {existing_template['id']})")
                    print(f"    Missing credential associations: {', '.join(c['name'] for c in missing_cred_assocs)}")
                else:
                    print(f"  ✓ {template_name} (exists, ID: {existing_template['id']})")
                    for cred in missing_cred_assocs:
                        controller.create(f"job_templates/{existing_template['id']}/credentials/",
                                         f"Associate credential {cred['name']} to {template_name}",
                                         {"id": cred["id"]})
                        print(f"    ✅ Associated missing credential: {cred['name']}")
                updated.append(template_name)
            else:
                if dry_run:
                    print(f"  [SKIP] {template_name} (exists, ID: {existing_template['id']}, complete)")
                else:
                    print(f"  ✓ {template_name} (exists, ID: {existing_template['id']}, complete)")
                skipped.append(template_name)
            continue

        # Create template
        if dry_run:
            print(f"  [CREATE] {template_name}")
            print(f"    Organization: {template_def['organization']}")
            print(f"    Inventory: {template_def['inventory']}")
            print(f"    Project: {template_def['project']}")
            print(f"    Playbook: {template_def['playbook']}")
            print(f"    Credentials: {', '.join(c['name'] for c in credentials)}")
            created.append(template_name)
            continue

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
        created.append(template_name)

    return {"created": created, "updated": updated, "skipped": skipped}


def setup_workflow(controller, dry_run):
    """Setup Workflow."""
    print("\n🔄 Workflow")
    print("=" * 60)

    # Load workflow definition
    workflow_file = HERE / "aap-resources" / "workflows" / "rhel-patch-eda-workflow.yml"
    workflow_def = load_yaml_file(workflow_file)

    workflow_name = workflow_def["name"]

    # Find organization
    org = controller.find("organizations", f"Organization: {workflow_def['organization']}",
                         name=workflow_def["organization"])
    if not org:
        raise SetupError(f"Organization '{workflow_def['organization']}' not found")

    # Check if workflow exists
    existing_workflow = controller.find("workflow_job_templates", f"Workflow: {workflow_name}", name=workflow_name)

    if existing_workflow:
        workflow_id = existing_workflow["id"]

        # Get existing workflow nodes
        existing_nodes = controller.rows(f"workflow_job_templates/{workflow_id}/workflow_nodes/",
                                        f"Workflow nodes for {workflow_name}")
        existing_node_map = {node["identifier"]: node for node in existing_nodes}

        # Check for missing nodes
        missing_nodes = []
        for node_def in workflow_def["nodes"]:
            if node_def["identifier"] not in existing_node_map:
                missing_nodes.append(node_def)

        # Check for missing links
        missing_links = []
        for node_def in workflow_def["nodes"]:
            if "success_nodes" in node_def and node_def["identifier"] in existing_node_map:
                parent_node = existing_node_map[node_def["identifier"]]
                success_nodes = parent_node.get("success_nodes", [])

                # Handle both integer ID array and dictionary array formats
                if success_nodes:
                    if isinstance(success_nodes[0], int):
                        # Integer ID format: [1, 2, 3]
                        existing_success_node_ids = set(success_nodes)
                    else:
                        # Dictionary format: [{"id": 1, ...}, {"id": 2, ...}]
                        existing_success_node_ids = {sn["id"] for sn in success_nodes}
                else:
                    existing_success_node_ids = set()

                for child_identifier in node_def["success_nodes"]:
                    if child_identifier in existing_node_map:
                        child_node_id = existing_node_map[child_identifier]["id"]
                        if child_node_id not in existing_success_node_ids:
                            missing_links.append((node_def["identifier"], child_identifier))

        if missing_nodes or missing_links:
            if dry_run:
                print(f"  [UPDATE] {workflow_name} (exists, ID: {workflow_id})")
                if missing_nodes:
                    print(f"    Missing nodes: {', '.join(n['identifier'] for n in missing_nodes)}")
                if missing_links:
                    print(f"    Missing links: {', '.join(f'{p} → {c}' for p, c in missing_links)}")
            else:
                print(f"  ✓ {workflow_name} (exists, ID: {workflow_id})")

                # Create missing nodes
                for node_def in missing_nodes:
                    jt = controller.find("job_templates", f"Job Template: {node_def['unified_job_template']}",
                                        name=node_def["unified_job_template"])
                    if not jt:
                        raise SetupError(f"Job Template '{node_def['unified_job_template']}' not found for workflow node")

                    node_payload = {
                        "identifier": node_def["identifier"],
                        "unified_job_template": jt["id"],
                    }

                    node_result = controller.create(f"workflow_job_templates/{workflow_id}/workflow_nodes/",
                                                   f"Create workflow node: {node_def['identifier']}",
                                                   node_payload)
                    existing_node_map[node_def["identifier"]] = node_result
                    print(f"    ✅ Created missing node: {node_def['identifier']}")

                # Create missing links
                for parent_identifier, child_identifier in missing_links:
                    parent_node_id = existing_node_map[parent_identifier]["id"]
                    child_node_id = existing_node_map[child_identifier]["id"]
                    controller.create(f"workflow_job_template_nodes/{parent_node_id}/success_nodes/",
                                     f"Link {parent_identifier} → {child_identifier}",
                                     {"id": child_node_id})
                    print(f"    ✅ Created missing link: {parent_identifier} → {child_identifier}")
        else:
            if dry_run:
                print(f"  [SKIP] {workflow_name} (exists, ID: {workflow_id}, complete)")
            else:
                print(f"  ✓ {workflow_name} (exists, ID: {workflow_id}, complete)")

        if not (missing_nodes or missing_links):
            return {"created": [], "updated": [], "skipped": [workflow_name]}
        else:
            return {"created": [], "updated": [workflow_name], "skipped": []}

    # Create workflow
    if dry_run:
        print(f"  [CREATE] {workflow_name}")
        print(f"    Organization: {workflow_def['organization']}")
        print(f"    Description: {workflow_def.get('description', '')}")
        print(f"    Nodes: {len(workflow_def['nodes'])}")
        for node in workflow_def["nodes"]:
            print(f"      - {node['identifier']}: {node['unified_job_template']}")
        return {"created": [workflow_name], "updated": [], "skipped": []}

    # Create workflow template
    payload = {
        "name": workflow_name,
        "organization": org["id"],
        "description": workflow_def.get("description", ""),
        "ask_variables_on_launch": workflow_def.get("ask_variables_on_launch", True),
        "extra_vars": yaml.dump(workflow_def.get("extra_vars", {})),
    }

    result = controller.create("workflow_job_templates/", f"Create Workflow: {workflow_name}", payload)
    workflow_id = result["id"]
    print(f"  ✅ Created {workflow_name} (ID: {workflow_id})")

    # Create workflow nodes
    node_id_map = {}  # identifier -> node_id
    for node in workflow_def["nodes"]:
        # Find job template
        jt = controller.find("job_templates", f"Job Template: {node['unified_job_template']}",
                            name=node["unified_job_template"])
        if not jt:
            raise SetupError(f"Job Template '{node['unified_job_template']}' not found for workflow node")

        node_payload = {
            "identifier": node["identifier"],
            "unified_job_template": jt["id"],
        }

        node_result = controller.create(f"workflow_job_templates/{workflow_id}/workflow_nodes/",
                                       f"Create workflow node: {node['identifier']}",
                                       node_payload)
        node_id_map[node["identifier"]] = node_result["id"]
        print(f"  ✅ Created node: {node['identifier']} → {node['unified_job_template']}")

    # Create success nodes (edges)
    for node in workflow_def["nodes"]:
        if "success_nodes" in node:
            parent_node_id = node_id_map[node["identifier"]]
            for child_identifier in node["success_nodes"]:
                child_node_id = node_id_map[child_identifier]
                controller.create(f"workflow_job_template_nodes/{parent_node_id}/success_nodes/",
                                 f"Link {node['identifier']} → {child_identifier}",
                                 {"id": child_node_id})
                print(f"  ✅ Linked: {node['identifier']} → {child_identifier} (on success)")

    return {"created": [workflow_name], "updated": [], "skipped": []}


def main():
    """Main entry point."""
    parser = argparse.ArgumentParser(
        description="Setup AAP resources for EDA-triggered Patch Workflow",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  # Dry-run mode (no changes)
  ./setup-eda-patch-workflow.py --dry-run

  # Create resources
  ./setup-eda-patch-workflow.py

Environment Variables:
  AAP_URL                      AAP base URL (required)
  AAP_TOKEN                    OAuth access token (required)

Prerequisites:
  - Organization: Default
  - Project: RHEL-Patch-Demo (must be synced)
  - Inventory: Workshop Inventory
  - Execution Environment: Default execution environment
  - Credentials: Workshop Credential, Satellite Lightspeed API, Slack Incoming Webhook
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
    print("AAP EDA Patch Workflow Setup")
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
        templates_result = setup_job_templates(controller, args.dry_run)
        workflow_result = setup_workflow(controller, args.dry_run)

        # Summary
        print("\n" + "=" * 60)
        print("Summary")
        print("=" * 60)

        total_created = (len(templates_result["created"]) +
                        len(workflow_result["created"]))
        total_updated = (len(templates_result["updated"]) +
                        len(workflow_result["updated"]))
        total_skipped = (len(templates_result["skipped"]) +
                        len(workflow_result["skipped"]))

        if args.dry_run:
            print(f"Would create: {total_created} resources")
            print(f"Would update: {total_updated} resources (add missing credentials/nodes/links)")
            print(f"Already complete: {total_skipped} resources")
            print("\nRun without --dry-run to apply changes")
        else:
            print(f"Created: {total_created} resources")
            print(f"Updated: {total_updated} resources (added missing credentials/nodes/links)")
            print(f"Skipped: {total_skipped} resources (already complete)")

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
