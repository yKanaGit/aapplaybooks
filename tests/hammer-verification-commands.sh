#!/bin/bash
# Hammer CLI verification commands for Satellite 6.18.3
# Run these commands on Satellite to verify JSON field names and options

set -euo pipefail

ORGANIZATION="Default Organization"

echo "=== Hammer CLI Verification Commands ==="
echo ""
echo "Run these on Satellite to verify field names and options:"
echo ""

echo "# 1. Organization list - verify JSON fields"
echo "hammer --output json organization list | jq '.'"
echo ""

echo "# 2. Content View list - verify JSON fields"
echo "hammer --output json content-view list --organization '${ORGANIZATION}' | jq '.[0]'"
echo ""

echo "# 3. Content View info - verify Versions array structure"
echo "hammer --output json content-view info --organization '${ORGANIZATION}' --name 'RHEL7' | jq '.Versions[0]'"
echo ""

echo "# 4. Repository list - verify JSON fields and content-view option"
echo "hammer --output json repository list --organization '${ORGANIZATION}' | jq '.[0]'"
echo ""

echo "# 5. Lifecycle Environment list - verify JSON fields"
echo "hammer --output json lifecycle-environment list --organization '${ORGANIZATION}' | jq '.[0]'"
echo ""

echo "# 6. Host list - verify JSON fields"
echo "hammer --output json host list --organization '${ORGANIZATION}' | jq '.[0] | keys'"
echo ""

echo "# 7. Package list - verify content-view-version option and JSON fields"
echo "hammer --output json package list --organization '${ORGANIZATION}' --content-view 'RHEL7' --per-page 5 | jq '.[0] | keys'"
echo ""

echo "# 8. Package list - check if --content-view-version option exists"
echo "hammer package list --help | grep -A 2 'content-view-version'"
echo ""

echo "# 9. Package fields - verify Version and Release fields"
echo "hammer --output json package list --organization '${ORGANIZATION}' --content-view 'RHEL7' --search 'name = curl' --per-page 5 | jq '.[0] | {Name, Version, Release, Epoch}'"
echo ""

echo "# 10. Content View filter - verify type options"
echo "hammer content-view filter create --help | grep -A 10 'type'"
echo ""

echo "# 11. Erratum list - verify host-id and errata-restrict-installable options"
echo "hammer erratum list --help | grep -E 'host-id|errata-restrict-installable|installable'"
echo ""

echo "# 12. Erratum list - verify JSON fields"
echo "hammer --output json erratum list --organization '${ORGANIZATION}' --per-page 5 | jq '.[0] | keys'"
echo ""

echo "# 13. Content View filter list - verify JSON fields"
echo "hammer --output json content-view filter list --organization '${ORGANIZATION}' --content-view 'RHEL7' | jq '.[0] | keys' || echo 'No filters found'"
echo ""
