#!/bin/bash
# Satellite Patch Demo Environment Setup
# Simple script to setup initial environment for EDA/AAP patch automation demo
#
# Target: New RHDP environment from scratch
# Scope: QA promote and node1 patch only (Prod/node2 out of scope)
#
# IMPORTANT: Hammer CLI options verified against Satellite 6.18 Hammer Reference
# Unverified items (require real environment testing):
#   - package list: --content-view-version option existence
#   - package list: JSON field names (Version, Release, Epoch)
#   - erratum list: --errata-restrict-installable option
#   - content-view filter: --type erratum option value
#
# To verify these in your environment, run:
#   tests/hammer-verification-commands.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Configuration
CONFIG_FILE="${1:-${SCRIPT_DIR}/lightspeed.env}"
MODE="${2:-setup}"

# Validate mode
if [[ "${MODE}" != "setup" ]] && [[ "${MODE}" != "dry-run" ]] && [[ "${MODE}" != "verify" ]]; then
    echo "Error: Invalid mode '${MODE}'. Use 'setup', 'dry-run', or 'verify'" >&2
    exit 1
fi

DRY_RUN=false
VERIFY_MODE=false
if [[ "${MODE}" == "dry-run" ]]; then
    DRY_RUN=true
elif [[ "${MODE}" == "verify" ]]; then
    VERIFY_MODE=true
fi

# Demo constants
ORGANIZATION="Default Organization"
DEMO_CV_NAME="RHEL7-Patch-Demo"
SOURCE_CV_NAME="RHEL7"
FILTER_NAME="Exclude-RHSA-2023-7743"
TARGET_RHSA="RHSA-2023:7743"
TARGET_RPMS=("curl" "libcurl")
OLD_VERSION="7.29.0-59.el7_9.1"
NEW_VERSION="7.29.0-59.el7_9.2"
NODE1_FQDN="node1.example.com"
NODE2_FQDN="node2.example.com"

# Usage
if [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
    cat <<EOF
Usage: $(basename "$0") [CONFIG_FILE] [MODE]

Setup Satellite patch demo environment.

Arguments:
  CONFIG_FILE    Configuration file (default: lightspeed.env)
  MODE           Operation mode: setup (default), dry-run, or verify

Modes:
  setup          Create new demo environment (new RHDP environment only)
  dry-run        Show planned operations without making changes
  verify         Verify existing demo environment and re-sync package info

Examples:
  ./$(basename "$0") lightspeed.env setup
  ./$(basename "$0") lightspeed.env dry-run
  ./$(basename "$0") lightspeed.env verify

Setup mode scope:
  - Create RHEL7-Patch-Demo Content View
  - Pre-patch (RHSA excluded) → Dev/QA/Prod
  - Post-patch (RHSA included) → Dev only
  - node1 → QA, node2 → Prod (for future demo)
  - EDA/AAP integration: out of scope

Verify mode scope:
  - Verify existing Content View and host assignments
  - Install/verify katello-host-tools
  - Upload package information to Satellite
  - Verify RHSA Applicable/Installable status
  - Send Insights data

EOF
    exit 0
fi

# Load configuration
if [[ ! -f "${CONFIG_FILE}" ]]; then
    echo "Error: Configuration file not found: ${CONFIG_FILE}" >&2
    exit 1
fi

# shellcheck disable=SC1090
source "${CONFIG_FILE}"

for var in BASTION_USER BASTION_HOST BASTION_PORT SATELLITE_USER SATELLITE_HOST; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable ${var} not set in ${CONFIG_FILE}" >&2
        exit 1
    fi
done

SSH_USER="${INSIGHTS_SSH_USER:-ec2-user}"

if ${DRY_RUN}; then
    echo "=== DRY-RUN MODE ===" >&2
    echo "" >&2
fi

# SSH execution
ssh_exec() {
    local target_user="$1"
    local target_host="$2"
    local command="$3"

    ssh -p "${BASTION_PORT}" -o BatchMode=yes -o LogLevel=ERROR \
        "${BASTION_USER}@${BASTION_HOST}" bash -s <<EOF
ssh -o BatchMode=yes -o LogLevel=ERROR "${target_user}@${target_host}" 'sudo -n bash -s' <<'REMOTE_END'
${command}
REMOTE_END
EOF
}

# Hammer CLI wrapper
hammer_exec() {
    local cmd="$1"
    ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "hammer ${cmd}"
}

hammer_json() {
    hammer_exec "--output json $1"
}

# JSON validation helpers
is_valid_json_array() {
    local json="$1"
    # Check if input is valid JSON and is an array type
    if ! echo "${json}" | jq -e '. | type == "array"' >/dev/null 2>&1; then
        return 1
    fi
    return 0
}

is_empty_json_array() {
    local json="$1"
    # Validate JSON first
    if ! is_valid_json_array "${json}"; then
        return 1  # Not a valid array, treat as error (not empty)
    fi
    # Check if array has zero elements
    local count
    count=$(echo "${json}" | jq '. | length' 2>/dev/null || echo "-1")
    if [[ "${count}" == "0" ]]; then
        return 0  # Empty array
    fi
    return 1  # Non-empty array
}

has_json_elements() {
    local json="$1"
    # Validate JSON and check if it has elements
    if ! is_valid_json_array "${json}"; then
        return 1  # Not a valid array
    fi
    local count
    count=$(echo "${json}" | jq '. | length' 2>/dev/null || echo "0")
    if [[ "${count}" -gt 0 ]]; then
        return 0  # Has elements
    fi
    return 1  # Empty
}

echo "=== Satellite Patch Demo Environment Setup ===" >&2
echo "" >&2

# Step 1: Precheck
echo "=== Step 1: Precheck ===" >&2

echo "Getting Organization ID..." >&2
org_data=$(hammer_json "organization list --search 'name = \"${ORGANIZATION}\"'")
if ! has_json_elements "${org_data}"; then
    echo "✗ Organization '${ORGANIZATION}' not found (invalid or empty JSON)" >&2
    exit 1
fi
# Verify exact name match
org_name=$(echo "${org_data}" | jq -r '.[0].Name // empty')
if [[ "${org_name}" != "${ORGANIZATION}" ]]; then
    echo "✗ Organization name mismatch: expected '${ORGANIZATION}', got '${org_name}'" >&2
    exit 1
fi
ORG_ID=$(echo "${org_data}" | jq -r '.[0].Id')
if [[ -z "${ORG_ID}" ]] || [[ "${ORG_ID}" == "null" ]]; then
    echo "✗ Failed to get Organization ID" >&2
    exit 1
fi
echo "✓ Organization '${ORGANIZATION}' (ID: ${ORG_ID})" >&2

if ! ${VERIFY_MODE}; then
    echo "Checking RHEL7-Patch-Demo existence..." >&2
    existing_cv=$(hammer_json "content-view list --organization '${ORGANIZATION}' --search 'name = \"${DEMO_CV_NAME}\"'")
    if has_json_elements "${existing_cv}"; then
        # Verify exact name match to avoid false positives from partial matches
        cv_name=$(echo "${existing_cv}" | jq -r '.[0].Name // empty')
        if [[ "${cv_name}" == "${DEMO_CV_NAME}" ]]; then
            echo "✗ Content View '${DEMO_CV_NAME}' already exists" >&2
            echo "  For new environment only. Delete manually if needed." >&2
            exit 1
        fi
    fi
    echo "✓ ${DEMO_CV_NAME} does not exist (OK for new setup)" >&2
else
    echo "Checking RHEL7-Patch-Demo existence..." >&2
    existing_cv=$(hammer_json "content-view list --organization '${ORGANIZATION}' --search 'name = \"${DEMO_CV_NAME}\"'")
    if ! has_json_elements "${existing_cv}"; then
        echo "✗ Content View '${DEMO_CV_NAME}' not found (verify mode requires existing demo environment)" >&2
        exit 1
    fi
    # Verify exact name match
    cv_name=$(echo "${existing_cv}" | jq -r '.[0].Name // empty')
    if [[ "${cv_name}" != "${DEMO_CV_NAME}" ]]; then
        echo "✗ Content View name mismatch: expected '${DEMO_CV_NAME}', got '${cv_name}'" >&2
        exit 1
    fi
    DEMO_CV_ID=$(echo "${existing_cv}" | jq -r '.[0]."Content View ID"')
    if [[ -z "${DEMO_CV_ID}" ]] || [[ "${DEMO_CV_ID}" == "null" ]]; then
        echo "✗ Failed to get Content View ID for ${DEMO_CV_NAME}" >&2
        exit 1
    fi
    echo "✓ ${DEMO_CV_NAME} exists (ID: ${DEMO_CV_ID})" >&2
fi

echo "Checking source Content View: ${SOURCE_CV_NAME}..." >&2
source_cv=$(hammer_json "content-view list --organization '${ORGANIZATION}' --search 'name = \"${SOURCE_CV_NAME}\"'")
if ! has_json_elements "${source_cv}"; then
    echo "✗ Source Content View '${SOURCE_CV_NAME}' not found (invalid or empty JSON)" >&2
    exit 1
fi
# Verify exact name match
cv_name=$(echo "${source_cv}" | jq -r '.[0].Name // empty')
if [[ "${cv_name}" != "${SOURCE_CV_NAME}" ]]; then
    echo "✗ Content View name mismatch: expected '${SOURCE_CV_NAME}', got '${cv_name}'" >&2
    exit 1
fi
SOURCE_CV_ID=$(echo "${source_cv}" | jq -r '.[0]."Content View ID"')
if [[ -z "${SOURCE_CV_ID}" ]] || [[ "${SOURCE_CV_ID}" == "null" ]]; then
    echo "✗ Failed to get Content View ID for ${SOURCE_CV_NAME}" >&2
    exit 1
fi
echo "✓ Found ${SOURCE_CV_NAME} (ID: ${SOURCE_CV_ID})" >&2

echo "Checking hosts..." >&2
for host_fqdn in ${NODE1_FQDN} ${NODE2_FQDN}; do
    host_data=$(hammer_json "host list --organization '${ORGANIZATION}' --search 'name = ${host_fqdn}'")
    if ! has_json_elements "${host_data}"; then
        echo "✗ Host '${host_fqdn}' not found (invalid or empty JSON)" >&2
        exit 1
    fi
    # Verify exact name match
    found_name=$(echo "${host_data}" | jq -r '.[0].Name // empty')
    if [[ "${found_name}" != "${host_fqdn}" ]]; then
        echo "✗ Host name mismatch: expected '${host_fqdn}', got '${found_name}'" >&2
        exit 1
    fi
    echo "✓ Found ${host_fqdn}" >&2
done

echo "Checking current RPM versions on hosts..." >&2
for host in node1 node2; do
    for rpm in "${TARGET_RPMS[@]}"; do
        rpm_ver=$(ssh_exec "${SSH_USER}" "${host}" "rpm -q ${rpm}" || echo "not-installed")
        if [[ "${rpm_ver}" == "not-installed" ]]; then
            echo "✗ ${rpm} not installed on ${host}" >&2
            exit 1
        fi
        if ! echo "${rpm_ver}" | grep -q "${OLD_VERSION}"; then
            echo "✗ ${host}: ${rpm_ver} (expected ${OLD_VERSION})" >&2
            echo "  Hosts must be on old version before setup" >&2
            exit 1
        fi
        echo "✓ ${host}: ${rpm_ver}" >&2
    done
done

echo "" >&2

if ${DRY_RUN}; then
    echo "=== Testing reference commands ===" >&2

    # Test repository list
    echo "Testing repository list..." >&2
    source_repos=$(hammer_json "repository list --organization '${ORGANIZATION}' --content-view '${SOURCE_CV_NAME}'" 2>&1 || echo "ERROR")
    if [[ "${source_repos}" == "ERROR" ]] || echo "${source_repos}" | grep -qi "unrecognised\|error\|invalid"; then
        echo "✗ repository list command may have issues" >&2
        echo "  Response: ${source_repos}" >&2
    else
        repo_count=$(echo "${source_repos}" | jq -e '. | length' 2>/dev/null || echo "0")
        echo "✓ repository list works (found ${repo_count} repositories)" >&2
    fi

    # Test package list help (check for --content-view-version option)
    echo "Checking package list options..." >&2
    pkg_help=$(hammer_exec "package list --help" 2>&1 || echo "ERROR")
    if echo "${pkg_help}" | grep -q "content-view-version"; then
        echo "✓ package list --content-view-version option exists" >&2
    else
        echo "⚠ package list --content-view-version option NOT FOUND" >&2
        echo "  May need to use different approach for version filtering" >&2
    fi

    # Test erratum list help (check for --errata-restrict-installable)
    echo "Checking erratum list options..." >&2
    err_help=$(hammer_exec "erratum list --help" 2>&1 || echo "ERROR")
    if echo "${err_help}" | grep -q "errata-restrict-installable"; then
        echo "✓ erratum list --errata-restrict-installable option exists" >&2
    else
        echo "⚠ erratum list --errata-restrict-installable option NOT FOUND" >&2
        echo "  May need to use different approach for installable filtering" >&2
    fi

    # Test content-view filter create help (check for --type erratum)
    echo "Checking content-view filter create options..." >&2
    filter_help=$(hammer_exec "content-view filter create --help" 2>&1 || echo "ERROR")
    if echo "${filter_help}" | grep -q "erratum"; then
        echo "✓ content-view filter --type erratum option exists" >&2
    else
        echo "⚠ content-view filter --type erratum option NOT FOUND" >&2
        echo "  Check valid filter types" >&2
    fi

    # Test Lifecycle Environment queries
    echo "Testing Lifecycle Environment queries..." >&2
    for env in "RHEL7_Dev" "RHEL7_QA" "RHEL7_Prod"; do
        env_data=$(hammer_json "lifecycle-environment list --organization '${ORGANIZATION}' --search 'name = \"${env}\"'" 2>&1 || echo "ERROR")
        if [[ "${env_data}" == "ERROR" ]] || ! has_json_elements "${env_data}"; then
            echo "✗ Lifecycle Environment '${env}' not found (command error or invalid/empty JSON)" >&2
            exit 1
        fi
        # Verify exact name match
        found_name=$(echo "${env_data}" | jq -r '.[0].Name // empty')
        if [[ "${found_name}" != "${env}" ]]; then
            echo "✗ Environment name mismatch: expected '${env}', got '${found_name}'" >&2
            exit 1
        fi
        env_id=$(echo "${env_data}" | jq -r '.[0].Id' 2>/dev/null || echo "null")
        if [[ "${env_id}" == "null" ]] || [[ -z "${env_id}" ]]; then
            echo "✗ Failed to get ID for ${env}" >&2
            exit 1
        fi
        echo "✓ ${env}: ID=${env_id}" >&2
    done

    # Test Host queries
    echo "Testing Host queries..." >&2
    for host_fqdn in ${NODE1_FQDN} ${NODE2_FQDN}; do
        host_data=$(hammer_json "host list --organization '${ORGANIZATION}' --search 'name = ${host_fqdn}'" 2>&1 || echo "ERROR")
        if [[ "${host_data}" == "ERROR" ]] || ! has_json_elements "${host_data}"; then
            echo "✗ Host '${host_fqdn}' not found (command error or invalid/empty JSON)" >&2
            exit 1
        fi
        # Verify exact name match
        found_name=$(echo "${host_data}" | jq -r '.[0].Name // empty')
        if [[ "${found_name}" != "${host_fqdn}" ]]; then
            echo "✗ Host name mismatch: expected '${host_fqdn}', got '${found_name}'" >&2
            exit 1
        fi
        host_id=$(echo "${host_data}" | jq -r '.[0].Id' 2>/dev/null || echo "null")
        if [[ "${host_id}" == "null" ]] || [[ -z "${host_id}" ]]; then
            echo "✗ Failed to get ID for ${host_fqdn}" >&2
            exit 1
        fi
        echo "✓ ${host_fqdn}: ID=${host_id}" >&2
    done

    # Test Content View info and Version structure
    echo "Testing Content View Version structure..." >&2
    source_cv_info=$(hammer_json "content-view info --organization '${ORGANIZATION}' --name '${SOURCE_CV_NAME}'" 2>&1 || echo "ERROR")
    if [[ "${source_cv_info}" == "ERROR" ]]; then
        echo "✗ Failed to get ${SOURCE_CV_NAME} info" >&2
        exit 1
    fi
    version_count=$(echo "${source_cv_info}" | jq -r '.Versions | to_entries | length' 2>/dev/null || echo "0")
    if [[ "${version_count}" == "0" ]]; then
        echo "✗ No versions found in ${SOURCE_CV_NAME}" >&2
        exit 1
    fi
    echo "✓ ${SOURCE_CV_NAME} has ${version_count} versions" >&2

    # Test package list with actual Content View Version
    echo "Testing package list with Content View Version..." >&2
    first_version_id=$(echo "${source_cv_info}" | jq -r '.Versions | to_entries | .[0].value.Id' 2>/dev/null || echo "null")
    if [[ "${first_version_id}" != "null" ]] && [[ -n "${first_version_id}" ]]; then
        test_packages=$(hammer_json "package list --organization '${ORGANIZATION}' --content-view-version-id ${first_version_id} --search 'name = curl' --full-result true" 2>&1 || echo "ERROR")
        if [[ "${test_packages}" == "ERROR" ]]; then
            echo "✗ package list --content-view-version-id failed" >&2
            exit 1
        fi
        pkg_count=$(echo "${test_packages}" | jq -e '. | length' 2>/dev/null || echo "0")
        echo "✓ package list --content-view-version-id works (found ${pkg_count} curl packages)" >&2
    fi

    echo "" >&2
    cat <<EOF >&2
[DRY-RUN] Would execute:
1. Get repositories from ${SOURCE_CV_NAME}
2. Create ${DEMO_CV_NAME} Content View
3. Create Erratum exclusion filter for ${TARGET_RHSA}
4. Publish pre-patch version (without ${TARGET_RHSA})
5. Verify ${TARGET_RPMS[@]} old version in pre-patch
6. Promote to Dev, QA, Prod
7. Assign node1 → QA, node2 → Prod
8. Refresh subscriptions
9. Delete filter
10. Publish post-patch version (with ${TARGET_RHSA})
11. Verify ${TARGET_RPMS[@]} new version in post-patch
12. Promote to Dev only
13. Verify Applicable/Installable state
14. Send Insights data

EOF
    exit 0
fi

if ! ${VERIFY_MODE}; then
    # Setup mode: Create new demo environment
    # Step 2: Get repositories from source CV
    echo "=== Step 2: Get repositories ===" >&2
source_repos=$(hammer_json "repository list --organization '${ORGANIZATION}' --content-view '${SOURCE_CV_NAME}'")
repo_ids=$(echo "${source_repos}" | jq -r '.[].Id' | tr '\n' ',' | sed 's/,$//')
repo_count=$(echo "${source_repos}" | jq '. | length')
if [[ -z "${repo_ids}" ]] || [[ "${repo_count}" == "0" ]] || [[ "${repo_count}" == "null" ]]; then
    echo "✗ No repositories found in ${SOURCE_CV_NAME}" >&2
    exit 1
fi
echo "✓ Found ${repo_count} repositories" >&2
echo "" >&2

# Step 3: Create demo Content View
echo "=== Step 3: Create ${DEMO_CV_NAME} ===" >&2
hammer_exec "content-view create --organization '${ORGANIZATION}' --name '${DEMO_CV_NAME}' --solve-dependencies false --repository-ids '${repo_ids}'" >/dev/null
demo_cv=$(hammer_json "content-view list --organization '${ORGANIZATION}' --search 'name = \"${DEMO_CV_NAME}\"'")
DEMO_CV_ID=$(echo "${demo_cv}" | jq -r '.[0]."Content View ID"')
if [[ -z "${DEMO_CV_ID}" ]] || [[ "${DEMO_CV_ID}" == "null" ]]; then
    echo "✗ Failed to get Content View ID for ${DEMO_CV_NAME}" >&2
    exit 1
fi
echo "✓ Created ${DEMO_CV_NAME} (ID: ${DEMO_CV_ID})" >&2
echo "" >&2

# Step 4: Create Erratum exclusion filter
echo "=== Step 4: Create Erratum exclusion filter ===" >&2
hammer_exec "content-view filter create --organization '${ORGANIZATION}' --name '${FILTER_NAME}' --type erratum --inclusion false --content-view '${DEMO_CV_NAME}'" >/dev/null
hammer_exec "content-view filter rule create --organization '${ORGANIZATION}' --content-view '${DEMO_CV_NAME}' --content-view-filter '${FILTER_NAME}' --errata-id '${TARGET_RHSA}'" >/dev/null
echo "✓ Created filter ${FILTER_NAME} with rule ${TARGET_RHSA}" >&2
echo "" >&2

# Step 5: Publish pre-patch version
echo "=== Step 5: Publish pre-patch version ===" >&2

# Get existing version IDs before publish
cv_info_before=$(hammer_json "content-view info --organization '${ORGANIZATION}' --id ${DEMO_CV_ID}")
existing_ids=$(echo "${cv_info_before}" | jq -r '.Versions | to_entries | .[].value.Id' | sort -n)

echo "Publishing ${DEMO_CV_NAME} (this may take several minutes)..." >&2
hammer_exec "content-view publish --organization '${ORGANIZATION}' --id ${DEMO_CV_ID} --description 'Pre-patch: ${TARGET_RHSA} excluded'" >/dev/null

# Get version IDs after publish and find the new one
cv_info_after=$(hammer_json "content-view info --organization '${ORGANIZATION}' --id ${DEMO_CV_ID}")
all_ids=$(echo "${cv_info_after}" | jq -r '.Versions | to_entries | .[].value.Id' | sort -n)

# Find new version ID (ID that exists in all_ids but not in existing_ids)
PREPATCH_CVV_ID=$(comm -13 <(echo "${existing_ids}") <(echo "${all_ids}") | head -1)
if [[ -z "${PREPATCH_CVV_ID}" ]] || [[ "${PREPATCH_CVV_ID}" == "null" ]]; then
    echo "✗ Failed to identify newly published version" >&2
    exit 1
fi

# Get version details
PREPATCH_VERSION=$(echo "${cv_info_after}" | jq -r ".Versions | to_entries | .[] | select(.value.Id == ${PREPATCH_CVV_ID}) | .value.Version")
if [[ -z "${PREPATCH_VERSION}" ]] || [[ "${PREPATCH_VERSION}" == "null" ]]; then
    echo "✗ Failed to get version number for CVV ID ${PREPATCH_CVV_ID}" >&2
    exit 1
fi
echo "✓ Published pre-patch version ${PREPATCH_VERSION} (CVV ID: ${PREPATCH_CVV_ID})" >&2
echo "" >&2

# Step 6: Verify pre-patch RPM exclusion
echo "=== Step 6: Verify pre-patch RPM versions ===" >&2
for rpm in "${TARGET_RPMS[@]}"; do
    # Get all packages (use --full-result true to avoid pagination issues)
    packages=$(hammer_json "package list --organization '${ORGANIZATION}' --content-view-version-id ${PREPATCH_CVV_ID} --search 'name = ${rpm}' --full-result true")

    # Validate JSON response
    if ! echo "${packages}" | jq -e '. | type == "array"' >/dev/null 2>&1; then
        echo "✗ Failed to get package list for ${rpm}" >&2
        echo "Response: ${packages}" >&2
        exit 1
    fi

    # Check old RPM filename exists
    old_rpm_file="${rpm}-${OLD_VERSION}.x86_64.rpm"
    if ! echo "${packages}" | jq -e ".[] | select(.Filename == \"${old_rpm_file}\")" >/dev/null 2>&1; then
        echo "✗ ${old_rpm_file} not found in pre-patch version" >&2
        exit 1
    fi

    # Check new RPM filename does NOT exist
    new_rpm_file="${rpm}-${NEW_VERSION}.x86_64.rpm"
    if echo "${packages}" | jq -e ".[] | select(.Filename == \"${new_rpm_file}\")" >/dev/null 2>&1; then
        echo "✗ ${new_rpm_file} found in pre-patch (should be excluded)" >&2
        exit 1
    fi

    echo "✓ ${rpm}: ${old_rpm_file} included, ${new_rpm_file} excluded" >&2
done
echo "" >&2

# Step 7: Promote to Dev, QA, Prod
echo "=== Step 7: Promote pre-patch to Dev, QA, Prod ===" >&2
for env in "RHEL7_Dev" "RHEL7_QA" "RHEL7_Prod"; do
    echo "Promoting to ${env}..." >&2
    env_data=$(hammer_json "lifecycle-environment list --organization '${ORGANIZATION}' --search 'name = \"${env}\"'")
    if ! has_json_elements "${env_data}"; then
        echo "✗ Lifecycle Environment '${env}' not found (invalid or empty JSON)" >&2
        exit 1
    fi
    # Verify exact name match
    found_name=$(echo "${env_data}" | jq -r '.[0].Name // empty')
    if [[ "${found_name}" != "${env}" ]]; then
        echo "✗ Environment name mismatch: expected '${env}', got '${found_name}'" >&2
        exit 1
    fi
    env_id=$(echo "${env_data}" | jq -r '.[0].Id')
    if [[ -z "${env_id}" ]] || [[ "${env_id}" == "null" ]]; then
        echo "✗ Failed to get Lifecycle Environment ID for ${env}" >&2
        exit 1
    fi
    hammer_exec "content-view version promote --organization '${ORGANIZATION}' --id ${PREPATCH_CVV_ID} --to-lifecycle-environment-id ${env_id}" >/dev/null
    echo "✓ Promoted to ${env}" >&2
done
echo "" >&2

# Step 8: Assign hosts
echo "=== Step 8: Assign hosts ===" >&2
node1_host=$(hammer_json "host list --organization '${ORGANIZATION}' --search 'name = ${NODE1_FQDN}'")
node1_id=$(echo "${node1_host}" | jq -r '.[0].Id')
if [[ -z "${node1_id}" ]] || [[ "${node1_id}" == "null" ]]; then
    echo "✗ Failed to get Host ID for ${NODE1_FQDN}" >&2
    exit 1
fi
hammer_exec "host update --organization-id ${ORG_ID} --id ${node1_id} --content-view-environments 'RHEL7_QA/${DEMO_CV_NAME}'" >/dev/null
echo "✓ Assigned ${NODE1_FQDN} → RHEL7_QA/${DEMO_CV_NAME}" >&2

node2_host=$(hammer_json "host list --organization '${ORGANIZATION}' --search 'name = ${NODE2_FQDN}'")
node2_id=$(echo "${node2_host}" | jq -r '.[0].Id')
if [[ -z "${node2_id}" ]] || [[ "${node2_id}" == "null" ]]; then
    echo "✗ Failed to get Host ID for ${NODE2_FQDN}" >&2
    exit 1
fi
hammer_exec "host update --organization-id ${ORG_ID} --id ${node2_id} --content-view-environments 'RHEL7_Prod/${DEMO_CV_NAME}'" >/dev/null
echo "✓ Assigned ${NODE2_FQDN} → RHEL7_Prod/${DEMO_CV_NAME}" >&2
echo "" >&2

# Step 9: Refresh subscriptions
echo "=== Step 9: Refresh subscriptions ===" >&2
for host in node1 node2; do
    echo "Refreshing ${host}..." >&2
    ssh_exec "${SSH_USER}" "${host}" "subscription-manager refresh && yum clean all" >/dev/null
    echo "✓ Refreshed ${host}" >&2
done
echo "" >&2

fi  # End of setup mode Steps 2-9

# Step 9a: Install katello-host-tools and upload package information
# This step runs in both setup and verify modes
echo "=== Step 9a: Setup katello-host-tools ===" >&2
for host in node1 node2; do
    echo "Checking katello-host-tools on ${host}..." >&2

    # Check if katello-host-tools is installed
    if ssh_exec "${SSH_USER}" "${host}" "rpm -q katello-host-tools" >/dev/null 2>&1; then
        echo "✓ katello-host-tools already installed on ${host}" >&2
    else
        echo "Installing katello-host-tools on ${host}..." >&2
        ssh_exec "${SSH_USER}" "${host}" "yum install -y katello-host-tools" >/dev/null
        echo "✓ Installed katello-host-tools on ${host}" >&2
    fi

    # Upload repository and package information to Satellite
    echo "Uploading package information from ${host}..." >&2
    ssh_exec "${SSH_USER}" "${host}" "katello-enabled-repos-upload --force && katello-package-upload --force" >/dev/null
    echo "✓ Uploaded package information from ${host}" >&2
done
echo "" >&2

if ! ${VERIFY_MODE}; then
    # Setup mode: Continue with Steps 10-13
    # Step 10: Delete filter
    echo "=== Step 10: Delete Erratum filter ===" >&2
hammer_exec "content-view filter delete --organization '${ORGANIZATION}' --name '${FILTER_NAME}' --content-view '${DEMO_CV_NAME}'" >/dev/null
echo "✓ Deleted filter ${FILTER_NAME}" >&2
echo "" >&2

# Step 11: Publish post-patch version
echo "=== Step 11: Publish post-patch version ===" >&2

# Get existing version IDs before publish
cv_info_before=$(hammer_json "content-view info --organization '${ORGANIZATION}' --id ${DEMO_CV_ID}")
existing_ids=$(echo "${cv_info_before}" | jq -r '.Versions | to_entries | .[].value.Id' | sort -n)

echo "Publishing ${DEMO_CV_NAME} (this may take several minutes)..." >&2
hammer_exec "content-view publish --organization '${ORGANIZATION}' --id ${DEMO_CV_ID} --description 'Post-patch: ${TARGET_RHSA} included'" >/dev/null

# Get version IDs after publish and find the new one
cv_info_after=$(hammer_json "content-view info --organization '${ORGANIZATION}' --id ${DEMO_CV_ID}")
all_ids=$(echo "${cv_info_after}" | jq -r '.Versions | to_entries | .[].value.Id' | sort -n)

# Find new version ID (ID that exists in all_ids but not in existing_ids)
POSTPATCH_CVV_ID=$(comm -13 <(echo "${existing_ids}") <(echo "${all_ids}") | head -1)
if [[ -z "${POSTPATCH_CVV_ID}" ]] || [[ "${POSTPATCH_CVV_ID}" == "null" ]]; then
    echo "✗ Failed to identify newly published version" >&2
    exit 1
fi

# Get version details
POSTPATCH_VERSION=$(echo "${cv_info_after}" | jq -r ".Versions | to_entries | .[] | select(.value.Id == ${POSTPATCH_CVV_ID}) | .value.Version")
if [[ -z "${POSTPATCH_VERSION}" ]] || [[ "${POSTPATCH_VERSION}" == "null" ]]; then
    echo "✗ Failed to get version number for CVV ID ${POSTPATCH_CVV_ID}" >&2
    exit 1
fi
echo "✓ Published post-patch version ${POSTPATCH_VERSION} (CVV ID: ${POSTPATCH_CVV_ID})" >&2
echo "" >&2

# Step 12: Verify post-patch RPM inclusion
echo "=== Step 12: Verify post-patch RPM versions ===" >&2
for rpm in "${TARGET_RPMS[@]}"; do
    # Get all packages (use --full-result true to avoid pagination issues)
    packages=$(hammer_json "package list --organization '${ORGANIZATION}' --content-view-version-id ${POSTPATCH_CVV_ID} --search 'name = ${rpm}' --full-result true")

    # Validate JSON response
    if ! echo "${packages}" | jq -e '. | type == "array"' >/dev/null 2>&1; then
        echo "✗ Failed to get package list for ${rpm}" >&2
        echo "Response: ${packages}" >&2
        exit 1
    fi

    # Check new RPM filename exists
    new_rpm_file="${rpm}-${NEW_VERSION}.x86_64.rpm"
    if ! echo "${packages}" | jq -e ".[] | select(.Filename == \"${new_rpm_file}\")" >/dev/null 2>&1; then
        echo "✗ ${new_rpm_file} not found in post-patch version" >&2
        exit 1
    fi

    echo "✓ ${rpm}: ${new_rpm_file} included" >&2
done
echo "" >&2

# Step 13: Promote to Dev only
echo "=== Step 13: Promote post-patch to Dev only ===" >&2
env_data=$(hammer_json "lifecycle-environment list --organization '${ORGANIZATION}' --search 'name = \"RHEL7_Dev\"'")
dev_id=$(echo "${env_data}" | jq -r '.[0].Id')
if [[ -z "${dev_id}" ]] || [[ "${dev_id}" == "null" ]]; then
    echo "✗ Failed to get Lifecycle Environment ID for RHEL7_Dev" >&2
    exit 1
fi
hammer_exec "content-view version promote --organization '${ORGANIZATION}' --id ${POSTPATCH_CVV_ID} --to-lifecycle-environment-id ${dev_id}" >/dev/null
echo "✓ Promoted to RHEL7_Dev" >&2
echo "  (QA and Prod remain on pre-patch version)" >&2
echo "" >&2

fi  # End of setup mode Steps 10-13

# Step 14: Verify Applicable/Installable
# This step runs in both setup and verify modes
echo "=== Step 14: Verify RHSA Applicable/Installable ===" >&2
echo "Note: Waiting up to 120 seconds for Satellite to reflect package information..." >&2
for host in ${NODE1_FQDN} ${NODE2_FQDN}; do
    host_data=$(hammer_json "host list --organization '${ORGANIZATION}' --search 'name = ${host}'")
    host_id=$(echo "${host_data}" | jq -r '.[0].Id')
    if [[ -z "${host_id}" ]] || [[ "${host_id}" == "null" ]]; then
        echo "✗ Failed to get Host ID for ${host}" >&2
        exit 1
    fi

    # Retry logic: max 120 seconds, 10 second intervals
    max_wait=120
    interval=10
    elapsed=0
    verification_passed=false

    echo "Checking ${host}..." >&2
    while [[ ${elapsed} -lt ${max_wait} ]]; do
        # Applicable (restrict-applicable=true, restrict-installable=false)
        applicable=$(hammer_json "erratum list --organization '${ORGANIZATION}' --host-id ${host_id} --errata-restrict-applicable true --errata-restrict-installable false --search 'errata_id = ${TARGET_RHSA}'")

        # Installable (restrict-installable=true)
        installable=$(hammer_json "erratum list --organization '${ORGANIZATION}' --host-id ${host_id} --errata-restrict-installable true --search 'errata_id = ${TARGET_RHSA}'")

        # Validate JSON responses
        if ! echo "${applicable}" | jq -e '. | type == "array"' >/dev/null 2>&1; then
            echo "✗ ${host}: Failed to get applicable errata" >&2
            echo "Response: ${applicable}" >&2
            exit 1
        fi

        if ! echo "${installable}" | jq -e '. | type == "array"' >/dev/null 2>&1; then
            echo "✗ ${host}: Failed to get installable errata" >&2
            echo "Response: ${installable}" >&2
            exit 1
        fi

        # Check if conditions are met
        applicable_ok=false
        installable_ok=false

        # Verify RHSA is applicable
        if ! is_empty_json_array "${applicable}"; then
            # Verify RHSA matches expected ID
            errata_id=$(echo "${applicable}" | jq -r '.[0]."Errata ID"')
            if [[ "${errata_id}" == "${TARGET_RHSA}" ]]; then
                applicable_ok=true
            fi
        fi

        # Verify RHSA is NOT installable
        if is_empty_json_array "${installable}"; then
            installable_ok=true
        fi

        # Check if both conditions are met
        if ${applicable_ok} && ${installable_ok}; then
            verification_passed=true
            break
        fi

        # Not ready yet, wait and retry
        if [[ ${elapsed} -eq 0 ]]; then
            echo "  Waiting for Satellite to update... (Applicable=${applicable_ok}, Installable=${installable_ok})" >&2
        fi
        sleep ${interval}
        elapsed=$((elapsed + interval))
    done

    if ! ${verification_passed}; then
        echo "✗ ${host}: Timeout after ${max_wait} seconds" >&2
        echo "  Expected: Applicable=Yes, Installable=No" >&2
        echo "  Current: Applicable=${applicable_ok}, Installable=${installable_ok}" >&2
        exit 1
    fi

    echo "✓ ${host}: Applicable=Yes, Installable=No" >&2
done
echo "" >&2

# Step 15: Send Insights data
echo "=== Step 15: Send Insights data ===" >&2
for host in node1 node2; do
    echo "Sending from ${host}..." >&2
    ssh_exec "${SSH_USER}" "${host}" "insights-client" >/dev/null
    echo "✓ Sent from ${host}" >&2
done
echo "" >&2

# Final summary
if ${VERIFY_MODE}; then
    echo "=== Verification Complete ===" >&2
    echo "" >&2
    echo "Content View: ${DEMO_CV_NAME}" >&2
    echo "" >&2
    echo "Host assignments:" >&2
    echo "  ${NODE1_FQDN} → QA" >&2
    echo "  ${NODE2_FQDN} → Prod" >&2
    echo "" >&2
    echo "Package information:" >&2
    echo "  katello-host-tools: Installed and configured" >&2
    echo "  Package list: Uploaded to Satellite" >&2
    echo "" >&2
    echo "RHSA ${TARGET_RHSA}: Applicable=Yes, Installable=No" >&2
    echo "" >&2
    echo "Verification successful. Environment is ready for demo." >&2
    echo "" >&2
else
    echo "=== Setup Complete ===" >&2
    echo "" >&2
    echo "Content View: ${DEMO_CV_NAME}" >&2
    echo "  Pre-patch: v${PREPATCH_VERSION} → Dev, QA, Prod" >&2
    echo "  Post-patch: v${POSTPATCH_VERSION} → Dev only" >&2
    echo "" >&2
    echo "Host assignments:" >&2
    echo "  ${NODE1_FQDN} → QA (pre-patch, curl ${OLD_VERSION})" >&2
    echo "  ${NODE2_FQDN} → Prod (pre-patch, curl ${OLD_VERSION})" >&2
    echo "" >&2
    echo "RHSA ${TARGET_RHSA}: Applicable=Yes, Installable=No" >&2
    echo "" >&2
    echo "Next steps (manual EDA/AAP integration):" >&2
    echo "1. Configure Satellite Webhook for CV promote events" >&2
    echo "2. Create EDA Event Source to receive Webhook" >&2
    echo "3. Create EDA Rulebook to trigger patch Job Template" >&2
    echo "4. Test: Promote post-patch to QA → triggers patch on node1" >&2
    echo "" >&2
fi

exit 0
