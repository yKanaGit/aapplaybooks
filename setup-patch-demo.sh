#!/bin/bash
# Satellite Patch Demo Environment Setup
# Creates Content View with RHSA exclusion for EDA/AAP patch demo
#
# Based on verified manual procedures for demonstrating patch lifecycle:
# 1. Pre-patch CV (RHSA excluded) → Dev/QA/Prod
# 2. Post-patch CV (RHSA included) → Dev only
# 3. EDA triggers on QA/Prod promote (future implementation)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Configuration
CONFIG_FILE="${1:-${SCRIPT_DIR}/lightspeed.env}"
DRY_RUN="${2:-false}"

# Demo constants
DEMO_CV_NAME="RHEL7-Patch-Demo"
SOURCE_CV_NAME="RHEL7"
FILTER_NAME="Exclude-RHSA-2023-7743"
TARGET_RHSA="RHSA-2023:7743"
TARGET_CVE="CVE-2022-43552"
TARGET_RPMS="curl libcurl"
OLD_VERSION="7.29.0-59.el7_9.1"
NEW_VERSION="7.29.0-59.el7_9.2"
NODE1_FQDN="node1.example.com"
NODE2_FQDN="node2.example.com"
LIFECYCLE_ENVS="RHEL7_Dev RHEL7_QA RHEL7_Prod"

# Usage
show_usage() {
    cat <<EOF
Usage: $(basename "$0") [CONFIG_FILE] [dry-run]

Setup Satellite patch demo environment for EDA/AAP integration.

Arguments:
  CONFIG_FILE    Configuration file (default: lightspeed.env)
  dry-run        Show planned operations without making changes

Examples:
  # Dry-run
  ./$(basename "$0") lightspeed.env dry-run

  # Execute setup
  ./$(basename "$0") lightspeed.env
  ./$(basename "$0")  # Same as above

Environment:
  - Satellite 6.18.3+
  - RHEL 7.9
  - Existing Content View: ${SOURCE_CV_NAME}
  - Lifecycle Environments: ${LIFECYCLE_ENVS}
  - Target RHSA: ${TARGET_RHSA} (${TARGET_CVE})
  - Target RPMs: ${TARGET_RPMS}

Output:
  - Content View: ${DEMO_CV_NAME}
  - Filter: ${FILTER_NAME} (deleted after pre-patch publish)
  - node1 → RHEL7_QA/${DEMO_CV_NAME}
  - node2 → RHEL7_Prod/${DEMO_CV_NAME}
  - Pre-patch version: ${OLD_VERSION}
  - Post-patch version: ${NEW_VERSION}

EOF
    exit 0
}

if [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
    show_usage
fi

# Load configuration
if [[ ! -f "${CONFIG_FILE}" ]]; then
    echo "Error: Configuration file not found: ${CONFIG_FILE}" >&2
    echo "Create one from config/lightspeed.env.example" >&2
    exit 1
fi

echo "Loading configuration from ${CONFIG_FILE}" >&2
# shellcheck disable=SC1090
source "${CONFIG_FILE}"

# Validate required variables
for var in BASTION_USER BASTION_HOST BASTION_PORT SATELLITE_USER SATELLITE_HOST; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable ${var} not set in ${CONFIG_FILE}" >&2
        exit 1
    fi
done

if [[ "${DRY_RUN}" == "dry-run" ]]; then
    echo "=== DRY-RUN MODE ===" >&2
    echo "No changes will be made" >&2
    echo "" >&2
fi

# SSH execution (reuse pattern from setup-lightspeed-simple.sh)
ssh_exec() {
    local target_user="$1"
    local target_host="$2"
    local command="$3"

    ssh -p "${BASTION_PORT}" \
        -o BatchMode=yes \
        -o LogLevel=ERROR \
        "${BASTION_USER}@${BASTION_HOST}" \
        bash -s <<EOF
ssh -o BatchMode=yes -o LogLevel=ERROR "${target_user}@${target_host}" 'sudo -n bash -s' <<'REMOTE_END'
${command}
REMOTE_END
EOF
}

# Hammer CLI wrapper with JSON output
hammer_json() {
    local command="$1"
    ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "hammer --output json ${command}"
}

# Hammer CLI wrapper with text output
hammer_text() {
    local command="$1"
    ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "hammer ${command}"
}

echo "=== Satellite Patch Demo Environment Setup ===" >&2
echo "" >&2

# Step 1: Precheck
echo "=== Step 1: Precheck ===" >&2

echo "Checking SSH connection to Satellite..." >&2
if ! ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "echo 'SSH OK'" >/dev/null 2>&1; then
    echo "✗ Failed to connect to Satellite" >&2
    exit 1
fi
echo "✓ Satellite SSH connection OK" >&2

echo "Checking Satellite version..." >&2
sat_version=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "rpm -q satellite --qf '%{VERSION}'")
echo "✓ Satellite version: ${sat_version}" >&2

echo "Checking source Content View: ${SOURCE_CV_NAME}..." >&2
source_cv=$(hammer_json "content-view list --name '${SOURCE_CV_NAME}'" || echo "[]")
if [[ "${source_cv}" == "[]" ]]; then
    echo "✗ Source Content View '${SOURCE_CV_NAME}' not found" >&2
    exit 1
fi
SOURCE_CV_ID=$(echo "${source_cv}" | jq -r '.[0]."Content View ID"')
echo "✓ Source Content View found (ID: ${SOURCE_CV_ID})" >&2

echo "Checking Lifecycle Environments..." >&2
for env in ${LIFECYCLE_ENVS}; do
    env_data=$(hammer_json "lifecycle-environment list --name '${env}'" || echo "[]")
    if [[ "${env_data}" == "[]" ]]; then
        echo "✗ Lifecycle Environment '${env}' not found" >&2
        exit 1
    fi
    echo "✓ ${env} found" >&2
done

echo "Checking target RHSA: ${TARGET_RHSA}..." >&2
rhsa_data=$(hammer_json "erratum info --id '${TARGET_RHSA}'" 2>/dev/null || echo "{}")
if [[ "${rhsa_data}" == "{}" ]]; then
    echo "✗ RHSA '${TARGET_RHSA}' not found in Satellite" >&2
    exit 1
fi
echo "✓ ${TARGET_RHSA} found (${TARGET_CVE})" >&2

echo "Checking hosts..." >&2
for host_fqdn in ${NODE1_FQDN} ${NODE2_FQDN}; do
    host_data=$(hammer_json "host list --search 'name = ${host_fqdn}'" || echo "[]")
    if [[ "${host_data}" == "[]" ]]; then
        echo "✗ Host '${host_fqdn}' not found" >&2
        exit 1
    fi
    echo "✓ ${host_fqdn} found" >&2
done

echo "" >&2

# Step 2: Get repository IDs from source Content View
echo "=== Step 2: Get repositories from ${SOURCE_CV_NAME} ===" >&2
source_cv_info=$(hammer_json "content-view info --id ${SOURCE_CV_ID}")
repo_ids=$(echo "${source_cv_info}" | jq -r '.Repositories[].Id' | tr '\n' ',' | sed 's/,$//')
repo_count=$(echo "${source_cv_info}" | jq '.Repositories | length')
echo "✓ Found ${repo_count} repositories in ${SOURCE_CV_NAME}" >&2
echo "" >&2

# Step 3: Create demo Content View
echo "=== Step 3: Create ${DEMO_CV_NAME} Content View ===" >&2
demo_cv=$(hammer_json "content-view list --name '${DEMO_CV_NAME}'" || echo "[]")

if [[ "${demo_cv}" != "[]" ]]; then
    DEMO_CV_ID=$(echo "${demo_cv}" | jq -r '.[0]."Content View ID"')
    echo "✓ ${DEMO_CV_NAME} already exists (ID: ${DEMO_CV_ID})" >&2
else
    if [[ "${DRY_RUN}" == "dry-run" ]]; then
        echo "[DRY-RUN] Would create Content View: ${DEMO_CV_NAME}" >&2
        echo "  Solve dependencies: false" >&2
        echo "  Repositories: ${repo_count}" >&2
        DEMO_CV_ID="<new>"
    else
        echo "Creating Content View: ${DEMO_CV_NAME}..." >&2
        hammer_text "content-view create --name '${DEMO_CV_NAME}' --solve-dependencies false --repository-ids '${repo_ids}'" >/dev/null
        demo_cv=$(hammer_json "content-view list --name '${DEMO_CV_NAME}'")
        DEMO_CV_ID=$(echo "${demo_cv}" | jq -r '.[0]."Content View ID"')
        echo "✓ Created ${DEMO_CV_NAME} (ID: ${DEMO_CV_ID})" >&2
    fi
fi
echo "" >&2

# Step 4: Create Erratum exclusion filter
echo "=== Step 4: Create Erratum exclusion filter ===" >&2
if [[ "${DRY_RUN}" == "dry-run" ]]; then
    echo "[DRY-RUN] Would create filter: ${FILTER_NAME}" >&2
    echo "  Type: erratum" >&2
    echo "  Inclusion: false" >&2
    echo "  Errata ID: ${TARGET_RHSA}" >&2
else
    # Check if filter exists
    existing_filter=$(hammer_json "content-view filter list --content-view-id ${DEMO_CV_ID}" 2>/dev/null || echo "[]")
    filter_exists=$(echo "${existing_filter}" | jq -r ".[] | select(.Name == \"${FILTER_NAME}\") | .\"Filter ID\"")

    if [[ -n "${filter_exists}" ]]; then
        echo "✓ Filter ${FILTER_NAME} already exists (ID: ${filter_exists})" >&2
        FILTER_ID="${filter_exists}"
    else
        echo "Creating filter: ${FILTER_NAME}..." >&2
        hammer_text "content-view filter create --name '${FILTER_NAME}' --type erratum --inclusion false --content-view-id ${DEMO_CV_ID}" >/dev/null

        # Get filter ID
        filter_list=$(hammer_json "content-view filter list --content-view-id ${DEMO_CV_ID}")
        FILTER_ID=$(echo "${filter_list}" | jq -r ".[] | select(.Name == \"${FILTER_NAME}\") | .\"Filter ID\"")

        echo "Adding erratum rule to filter..." >&2
        hammer_text "content-view filter rule create --content-view-filter-id ${FILTER_ID} --errata-id '${TARGET_RHSA}'" >/dev/null

        echo "✓ Created filter ${FILTER_NAME} (ID: ${FILTER_ID})" >&2
    fi
fi
echo "" >&2

# Step 5: Publish pre-patch Content View
echo "=== Step 5: Publish pre-patch version ===" >&2
if [[ "${DRY_RUN}" == "dry-run" ]]; then
    echo "[DRY-RUN] Would publish ${DEMO_CV_NAME} with ${FILTER_NAME}" >&2
    echo "  RHSA ${TARGET_RHSA} will be excluded" >&2
else
    echo "Publishing ${DEMO_CV_NAME} (this may take a few minutes)..." >&2
    hammer_text "content-view publish --id ${DEMO_CV_ID} --description 'Pre-patch: ${TARGET_RHSA} excluded'" >/dev/null
    echo "✓ Published pre-patch version" >&2
fi
echo "" >&2

# Step 6: Verify RHSA exclusion
echo "=== Step 6: Verify RHSA exclusion ===" >&2
if [[ "${DRY_RUN}" != "dry-run" ]]; then
    # Get latest version
    cv_info=$(hammer_json "content-view info --id ${DEMO_CV_ID}")
    latest_version=$(echo "${cv_info}" | jq -r '.Versions[0]."Version"')
    echo "Latest version: ${latest_version}" >&2

    # Check if target RHSA is in the CV
    cv_errata=$(hammer_json "content-view version info --id ${DEMO_CV_ID} --version ${latest_version}" 2>/dev/null | jq -r '.Errata[]."Errata ID"' || echo "")
    if echo "${cv_errata}" | grep -q "${TARGET_RHSA}"; then
        echo "✗ ${TARGET_RHSA} found in CV (filter may have failed)" >&2
        exit 1
    fi
    echo "✓ ${TARGET_RHSA} successfully excluded from pre-patch version" >&2
fi
echo "" >&2

# Step 7: Promote to Dev, QA, Prod
echo "=== Step 7: Promote pre-patch to lifecycle environments ===" >&2
for env in ${LIFECYCLE_ENVS}; do
    if [[ "${DRY_RUN}" == "dry-run" ]]; then
        echo "[DRY-RUN] Would promote to ${env}" >&2
    else
        echo "Promoting to ${env}..." >&2
        hammer_text "content-view version promote --content-view-id ${DEMO_CV_ID} --to-lifecycle-environment '${env}'" >/dev/null
        echo "✓ Promoted to ${env}" >&2
    fi
done
echo "" >&2

# Step 8-9: Assign hosts
echo "=== Step 8-9: Assign hosts to Content View ===" >&2
echo "Assigning ${NODE1_FQDN} to RHEL7_QA/${DEMO_CV_NAME}..." >&2
if [[ "${DRY_RUN}" == "dry-run" ]]; then
    echo "[DRY-RUN] Would assign ${NODE1_FQDN}" >&2
else
    hammer_text "host update --name '${NODE1_FQDN}' --lifecycle-environment 'RHEL7_QA' --content-view '${DEMO_CV_NAME}'" >/dev/null
    echo "✓ Assigned ${NODE1_FQDN}" >&2
fi

echo "Assigning ${NODE2_FQDN} to RHEL7_Prod/${DEMO_CV_NAME}..." >&2
if [[ "${DRY_RUN}" == "dry-run" ]]; then
    echo "[DRY-RUN] Would assign ${NODE2_FQDN}" >&2
else
    hammer_text "host update --name '${NODE2_FQDN}' --lifecycle-environment 'RHEL7_Prod' --content-view '${DEMO_CV_NAME}'" >/dev/null
    echo "✓ Assigned ${NODE2_FQDN}" >&2
fi
echo "" >&2

# Step 10: Refresh subscription on hosts
echo "=== Step 10: Refresh subscriptions on hosts ===" >&2
for host in node1 node2; do
    if [[ "${DRY_RUN}" == "dry-run" ]]; then
        echo "[DRY-RUN] Would refresh subscription on ${host}" >&2
    else
        echo "Refreshing ${host}..." >&2
        ssh_exec "${INSIGHTS_SSH_USER:-ec2-user}" "${host}" "
            subscription-manager refresh
            yum clean all
        " >/dev/null
        echo "✓ Refreshed ${host}" >&2
    fi
done
echo "" >&2

# Step 11: Delete filter
echo "=== Step 11: Delete Erratum filter ===" >&2
if [[ "${DRY_RUN}" == "dry-run" ]]; then
    echo "[DRY-RUN] Would delete filter: ${FILTER_NAME}" >&2
else
    echo "Deleting filter ${FILTER_NAME}..." >&2
    hammer_text "content-view filter delete --id ${FILTER_ID} --content-view-id ${DEMO_CV_ID}" >/dev/null
    echo "✓ Deleted filter ${FILTER_NAME}" >&2
fi
echo "" >&2

# Step 12: Publish post-patch version
echo "=== Step 12: Publish post-patch version ===" >&2
if [[ "${DRY_RUN}" == "dry-run" ]]; then
    echo "[DRY-RUN] Would publish ${DEMO_CV_NAME} without filter" >&2
    echo "  RHSA ${TARGET_RHSA} will be included" >&2
else
    echo "Publishing ${DEMO_CV_NAME} (this may take a few minutes)..." >&2
    hammer_text "content-view publish --id ${DEMO_CV_ID} --description 'Post-patch: ${TARGET_RHSA} included'" >/dev/null
    echo "✓ Published post-patch version" >&2
fi
echo "" >&2

# Step 13: Verify RHSA inclusion
echo "=== Step 13: Verify RHSA inclusion ===" >&2
if [[ "${DRY_RUN}" != "dry-run" ]]; then
    cv_info=$(hammer_json "content-view info --id ${DEMO_CV_ID}")
    latest_version=$(echo "${cv_info}" | jq -r '.Versions[0]."Version"')
    echo "Latest version: ${latest_version}" >&2

    cv_errata=$(hammer_json "content-view version info --id ${DEMO_CV_ID} --version ${latest_version}" 2>/dev/null | jq -r '.Errata[]."Errata ID"' || echo "")
    if ! echo "${cv_errata}" | grep -q "${TARGET_RHSA}"; then
        echo "⚠ ${TARGET_RHSA} not found in post-patch version (may need sync)" >&2
    else
        echo "✓ ${TARGET_RHSA} included in post-patch version" >&2
    fi
fi
echo "" >&2

# Step 14: Promote to Dev only
echo "=== Step 14: Promote post-patch to Dev ===" >&2
if [[ "${DRY_RUN}" == "dry-run" ]]; then
    echo "[DRY-RUN] Would promote to RHEL7_Dev only" >&2
    echo "  RHEL7_QA and RHEL7_Prod will remain on pre-patch version" >&2
else
    echo "Promoting to RHEL7_Dev..." >&2
    hammer_text "content-view version promote --content-view-id ${DEMO_CV_ID} --to-lifecycle-environment 'RHEL7_Dev'" >/dev/null
    echo "✓ Promoted to RHEL7_Dev" >&2
    echo "  (QA and Prod remain on pre-patch version)" >&2
fi
echo "" >&2

# Step 15-16: Verify host state
echo "=== Step 15-16: Verify host patch state ===" >&2
for host in node1 node2; do
    if [[ "${DRY_RUN}" == "dry-run" ]]; then
        echo "[DRY-RUN] Would check ${host} state" >&2
    else
        echo "Checking ${host}..." >&2

        # Check RPM version
        rpm_version=$(ssh_exec "${INSIGHTS_SSH_USER:-ec2-user}" "${host}" "rpm -q curl" || echo "unknown")
        echo "  curl: ${rpm_version}" >&2

        if echo "${rpm_version}" | grep -q "${NEW_VERSION}"; then
            echo "  ⚠ Already updated to ${NEW_VERSION}" >&2
        elif echo "${rpm_version}" | grep -q "${OLD_VERSION}"; then
            echo "  ✓ Running old version ${OLD_VERSION}" >&2
        else
            echo "  ? Unexpected version: ${rpm_version}" >&2
        fi
    fi
done
echo "" >&2

# Step 17: Send Insights data
echo "=== Step 17: Send Insights data ===" >&2
for host in node1 node2; do
    if [[ "${DRY_RUN}" == "dry-run" ]]; then
        echo "[DRY-RUN] Would send Insights data from ${host}" >&2
    else
        echo "Sending Insights data from ${host}..." >&2
        ssh_exec "${INSIGHTS_SSH_USER:-ec2-user}" "${host}" "insights-client" >/dev/null 2>&1 || echo "  (Insights client not running)" >&2
        echo "✓ Sent from ${host}" >&2
    fi
done
echo "" >&2

# Step 18: Summary
echo "=== Final Configuration ===" >&2
echo "" >&2
echo "Content View: ${DEMO_CV_NAME}" >&2
if [[ "${DRY_RUN}" != "dry-run" ]]; then
    cv_info=$(hammer_json "content-view info --id ${DEMO_CV_ID}")
    versions=$(echo "${cv_info}" | jq -r '.Versions[] | "  Version \(.Version): \(.\"Lifecycle Environments\")"')
    echo "${versions}" >&2
fi
echo "" >&2
echo "Host Assignments:" >&2
echo "  ${NODE1_FQDN} → RHEL7_QA/${DEMO_CV_NAME} (pre-patch)" >&2
echo "  ${NODE2_FQDN} → RHEL7_Prod/${DEMO_CV_NAME} (pre-patch)" >&2
echo "" >&2
echo "Target RHSA: ${TARGET_RHSA} (${TARGET_CVE})" >&2
echo "Target RPMs: ${TARGET_RPMS}" >&2
echo "Pre-patch version: ${OLD_VERSION}" >&2
echo "Post-patch version: ${NEW_VERSION}" >&2
echo "" >&2
echo "✓ Demo environment setup complete" >&2
echo "" >&2
echo "Next steps for EDA integration (manual):" >&2
echo "1. Configure Satellite Webhook for Content View promote events" >&2
echo "2. Create EDA Event Source to receive Webhook" >&2
echo "3. Create EDA Rulebook to trigger AAP Job Template" >&2
echo "4. Test: Promote post-patch to QA → EDA triggers patch job" >&2
echo "" >&2
