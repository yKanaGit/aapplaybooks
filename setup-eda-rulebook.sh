#!/bin/bash
# EDA Rulebook Environment Setup for RHDP
# Sets up OSS ansible-rulebook environment on ansible-1 server

set +x
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Default configuration
CONFIG_FILE="${1:-${SCRIPT_DIR}/lightspeed.env}"
MODE="${2:-setup}"
DRY_RUN="${DRY_RUN:-false}"

# EDA environment settings
EDA_VENV_PATH="~/eda-demo/venv"
EDA_COLLECTIONS_PATH="~/eda-demo/collections"
EDA_RULEBOOK_DIR="~/eda-demo"
EDA_RULEBOOK_FILE="satellite-promote.yml"
EDA_WEBHOOK_PORT="5000"

# Verified package versions
ANSIBLE_CORE_VERSION="2.19.15"
ANSIBLE_RULEBOOK_VERSION="1.3.2"
ANSIBLE_EDA_COLLECTION_VERSION="2.13.0"
JAVA_VERSION="17"

# Show usage
show_usage() {
    cat <<EOF
Usage: $(basename "$0") [CONFIG_FILE] [MODE]

Setup OSS ansible-rulebook environment on ansible-1 server.

Arguments:
  CONFIG_FILE    Configuration file (default: lightspeed.env)
  MODE           Operation mode: precheck|setup|deploy|dry-run (default: setup)

Modes:
  precheck    Check SSH connection, OS version, Python, Java
  setup       Install ansible-rulebook and dependencies (run after precheck)
  deploy      Deploy rulebook and management scripts (run after setup)
  dry-run     Show what would be done without making changes

Examples:
  # Precheck only
  ./$(basename "$0") lightspeed.env precheck

  # Dry-run mode
  DRY_RUN=true ./$(basename "$0") lightspeed.env setup
  ./$(basename "$0") lightspeed.env dry-run

  # Full setup and deployment
  ./$(basename "$0") lightspeed.env precheck
  ./$(basename "$0") lightspeed.env setup
  ./$(basename "$0") lightspeed.env deploy

Configuration:
  Uses BASTION_USER, BASTION_HOST, BASTION_PORT from lightspeed.env
  (ansible-1 IS the bastion in this environment)

Prerequisites:
  - lightspeed.env with BASTION_* variables
  - SSH key-based authentication to ansible-1
  - sudo access on ansible-1

Environment Variables:
  SATELLITE_URL       Satellite URL (required for deploy mode)
  SATELLITE_USERNAME  Satellite admin username (required for deploy mode)
  SATELLITE_PASSWORD  Satellite admin password (required for deploy mode)

EOF
    exit 0
}

# Check for help
if [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
    show_usage
fi

# Dry-run mode
if [[ "${MODE}" == "dry-run" ]]; then
    DRY_RUN=true
    MODE="setup"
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
for var in BASTION_USER BASTION_HOST BASTION_PORT; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable ${var} not set in ${CONFIG_FILE}" >&2
        exit 1
    fi
done

# ansible-1 IS the bastion in this environment
EDA_SERVER_USER="${BASTION_USER}"
EDA_SERVER_HOST="${BASTION_HOST}"
EDA_SERVER_PORT="${BASTION_PORT}"

echo "EDA Server: ${EDA_SERVER_USER}@${EDA_SERVER_HOST}:${EDA_SERVER_PORT}" >&2
if [[ "${DRY_RUN}" == "true" ]]; then
    echo "⚠️  DRY-RUN MODE: No changes will be made" >&2
fi

# Execute command on ansible-1 via SSH
# Output: stdout only (errors go to stderr)
ssh_exec() {
    local command="$1"

    if [[ "${DRY_RUN}" == "true" ]] && [[ "${2:-}" != "readonly" ]]; then
        echo "[DRY-RUN] Would execute on ansible-1:" >&2
        echo "${command}" >&2
        return 0
    fi

    ssh -p "${EDA_SERVER_PORT}" \
        -o BatchMode=yes \
        -o LogLevel=ERROR \
        "${EDA_SERVER_USER}@${EDA_SERVER_HOST}" \
        bash -s <<EOF
${command}
EOF
}

# Check if ansible-rulebook is running
check_rulebook_running() {
    if ssh_exec "pgrep -f 'ansible-rulebook.*satellite-promote' >/dev/null 2>&1" readonly; then
        return 0
    else
        return 1
    fi
}

satellite_get() {
    local credentials="${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}"
    credentials=${credentials//\\/\\\\}
    credentials=${credentials//\"/\\\"}
    credentials=${credentials//$'\n'/\\n}
    credentials=${credentials//$'\r'/\\r}
    printf 'user = "%s"\n' "${credentials}" |
        curl -q --config - --fail --silent --show-error --insecure --max-time 30 "$1"
}

# === PRECHECK MODE ===
if [[ "${MODE}" == "precheck" ]]; then
    echo "=== EDA Rulebook Setup Precheck ===" >&2

    echo "Testing SSH connection to ansible-1..." >&2
    if ssh_exec "echo 'SSH OK'" readonly >/dev/null; then
        echo "✓ ansible-1 SSH connection OK" >&2
    else
        echo "✗ Failed to connect to ansible-1" >&2
        exit 1
    fi

    echo "Checking RHEL version..." >&2
    rhel_version=$(ssh_exec "cat /etc/redhat-release" readonly)
    echo "  ${rhel_version}" >&2
    if echo "${rhel_version}" | grep -q "release 9"; then
        echo "✓ RHEL 9 detected" >&2
    else
        echo "⚠ Expected RHEL 9, got: ${rhel_version}" >&2
    fi

    echo "Checking Python 3.11..." >&2
    python_version=$(ssh_exec "python3.11 --version 2>&1 || echo 'Not found'" readonly)
    echo "  ${python_version}" >&2
    if echo "${python_version}" | grep -q "Python 3.11"; then
        echo "✓ Python 3.11 available" >&2
    else
        echo "⚠ Python 3.11 not found (will be installed during setup)" >&2
    fi

    echo "Checking Java ${JAVA_VERSION}..." >&2
    java_version=$(ssh_exec "java -version 2>&1 | head -1 || echo 'Not found'" readonly)
    echo "  ${java_version}" >&2
    if echo "${java_version}" | grep -q "${JAVA_VERSION}"; then
        echo "✓ Java ${JAVA_VERSION} available" >&2
    else
        echo "⚠ Java ${JAVA_VERSION} not found (will be installed during setup)" >&2
    fi

    echo "Checking existing EDA environment..." >&2
    if ssh_exec "test -d ${EDA_VENV_PATH}" readonly 2>/dev/null; then
        echo "⚠ EDA virtual environment already exists: ${EDA_VENV_PATH}" >&2
        echo "  Existing installation will be reused where possible" >&2
    else
        echo "✓ No existing EDA environment (clean install)" >&2
    fi

    echo "Checking ansible-rulebook process..." >&2
    if check_rulebook_running; then
        echo "⚠ ansible-rulebook is currently running" >&2
        echo "  IMPORTANT: Stop ansible-rulebook before setup or deploy" >&2
        echo "  ssh -p ${EDA_SERVER_PORT} ${EDA_SERVER_USER}@${EDA_SERVER_HOST}" >&2
        echo "  cd ${EDA_RULEBOOK_DIR} && ./manage-rulebook.sh stop" >&2
    else
        echo "✓ ansible-rulebook not running" >&2
    fi

    echo "" >&2
    echo "✅ Precheck completed" >&2
    echo "" >&2
    echo "Next steps:" >&2
    echo "  1. If ansible-rulebook is running, stop it first" >&2
    echo "  2. Run setup: $0 ${CONFIG_FILE} setup" >&2
    echo "  3. Run deploy: $0 ${CONFIG_FILE} deploy" >&2
    exit 0
fi

# === SETUP MODE ===
if [[ "${MODE}" == "setup" ]]; then
    echo "=== EDA Rulebook Setup ===" >&2

    # Check if ansible-rulebook is running
    if check_rulebook_running; then
        echo "Error: ansible-rulebook is currently running" >&2
        echo "Stop it before running setup" >&2
        exit 1
    fi

    echo "Installing ansible-rulebook and dependencies..." >&2

    # Install OS packages
    echo "Installing OS packages (python3.11, pip, java-${JAVA_VERSION})..." >&2
    ssh_exec "sudo -n dnf install -y python3.11 python3.11-pip java-${JAVA_VERSION}-openjdk-devel" >&2

    # Create directory structure
    echo "Creating EDA directory structure..." >&2
    ssh_exec "mkdir -p ${EDA_RULEBOOK_DIR}/collections" >&2

    # Create or update Python virtual environment
    if ssh_exec "test -d ${EDA_VENV_PATH}" readonly 2>/dev/null; then
        echo "Reusing existing Python virtual environment..." >&2
    else
        echo "Creating Python virtual environment..." >&2
        ssh_exec "python3.11 -m venv ${EDA_VENV_PATH}" >&2
    fi

    # Install/upgrade pip
    echo "Upgrading pip..." >&2
    ssh_exec "${EDA_VENV_PATH}/bin/pip install --upgrade pip setuptools wheel" >&2

    # Install ansible-core
    echo "Installing ansible-core ${ANSIBLE_CORE_VERSION}..." >&2
    ssh_exec "${EDA_VENV_PATH}/bin/pip install ansible-core==${ANSIBLE_CORE_VERSION}" >&2

    # Install ansible-rulebook
    echo "Installing ansible-rulebook ${ANSIBLE_RULEBOOK_VERSION}..." >&2
    ssh_exec "${EDA_VENV_PATH}/bin/pip install ansible-rulebook==${ANSIBLE_RULEBOOK_VERSION}" >&2

    # Install ansible-runner
    echo "Installing ansible-runner..." >&2
    ssh_exec "${EDA_VENV_PATH}/bin/pip install ansible-runner" >&2

    # Install ansible.eda collection
    echo "Installing ansible.eda collection ${ANSIBLE_EDA_COLLECTION_VERSION}..." >&2
    ssh_exec "ANSIBLE_COLLECTIONS_PATH=${EDA_COLLECTIONS_PATH} ${EDA_VENV_PATH}/bin/ansible-galaxy collection install ansible.eda:==${ANSIBLE_EDA_COLLECTION_VERSION}" >&2

    # Verify installation
    echo "" >&2
    echo "Verifying installation..." >&2
    ansible_version=$(ssh_exec "${EDA_VENV_PATH}/bin/ansible --version | head -1" readonly)
    rulebook_version=$(ssh_exec "${EDA_VENV_PATH}/bin/ansible-rulebook --version | head -1" readonly)
    java_home=$(ssh_exec "dirname \$(dirname \$(readlink -f \$(which java)))" readonly)

    echo "  ansible-core: ${ansible_version}" >&2
    echo "  ansible-rulebook: ${rulebook_version}" >&2
    echo "  JAVA_HOME: ${java_home}" >&2

    echo "" >&2
    echo "✅ Setup completed successfully" >&2
    echo "" >&2
    echo "Next steps:" >&2
    echo "  1. Deploy rulebook: $0 ${CONFIG_FILE} deploy" >&2
    echo "  2. Configure environment variables on ansible-1" >&2
    echo "  3. Start rulebook: cd ${EDA_RULEBOOK_DIR} && ./manage-rulebook.sh start" >&2

    exit 0
fi

# === DEPLOY MODE ===
if [[ "${MODE}" == "deploy" ]]; then
    echo "=== Deploy EDA Rulebook ===" >&2

    # Check if ansible-rulebook is running
    if check_rulebook_running; then
        echo "Error: ansible-rulebook is currently running" >&2
        echo "Stop it before running deploy" >&2
        exit 1
    fi

    # Check if rulebook source exists
    if [[ ! -f "${SCRIPT_DIR}/eda-rulebooks/${EDA_RULEBOOK_FILE}" ]]; then
        echo "Error: Rulebook not found: ${SCRIPT_DIR}/eda-rulebooks/${EDA_RULEBOOK_FILE}" >&2
        exit 1
    fi

    # Get Satellite credentials
    SATELLITE_URL="${SATELLITE_URL:-}"
    SATELLITE_USERNAME="${SATELLITE_USERNAME:-}"
    SATELLITE_PASSWORD="${SATELLITE_PASSWORD:-}"

    if [[ "${EDA_SETUP_MANAGED:-}" == 1 ]] &&
        [[ -z "${SATELLITE_URL}" || -z "${SATELLITE_USERNAME}" || -z "${SATELLITE_PASSWORD}" ]]; then
        echo "Error: Satellite API credentials are required for managed deployment" >&2
        exit 1
    fi
    if [[ -z "${SATELLITE_URL}" ]]; then
        read -rp "Satellite URL (e.g., https://satellite.example.com): " SATELLITE_URL
    fi
    if [[ -z "${SATELLITE_USERNAME}" ]]; then
        read -rp "Satellite username: " SATELLITE_USERNAME
    fi
    if [[ -z "${SATELLITE_PASSWORD}" ]]; then
        IFS= read -rsp "Satellite password: " SATELLITE_PASSWORD
        echo "" >&2
    fi

    # Get Organization ID
    echo "Fetching Satellite Organization ID..." >&2
    org_response=$(satellite_get "${SATELLITE_URL}/katello/api/organizations?search=name%3D%22Default%20Organization%22")
    org_id=$(jq -er '[.results[] | select(.name == "Default Organization")] |
        select(length == 1) | .[0].id | numbers' <<< "${org_response}") || org_id=

    if [[ -z "${org_id}" ]]; then
        echo "Error: Failed to fetch Organization ID from Satellite" >&2
        echo "Check Satellite URL and credentials" >&2
        exit 1
    fi
    echo "  Organization ID: ${org_id}" >&2

    # Get Content View ID
    echo "Fetching Content View ID for RHEL7-Patch-Demo..." >&2
    cv_response=$(satellite_get "${SATELLITE_URL}/katello/api/content_views?search=name%3D%22RHEL7-Patch-Demo%22&organization_id=${org_id}")
    cv_id=$(jq -er '[.results[] | select(.name == "RHEL7-Patch-Demo")] |
        select(length == 1) | .[0].id | numbers' <<< "${cv_response}") || cv_id=

    if [[ -z "${cv_id}" ]]; then
        echo "Error: Failed to fetch Content View ID for RHEL7-Patch-Demo" >&2
        echo "Make sure the Content View exists in Satellite" >&2
        exit 1
    fi
    echo "  Content View ID: ${cv_id}" >&2

    # Get ansible-1 internal IP address (use routing info)
    echo "Detecting ansible-1 internal IP address..." >&2
    # Get Satellite hostname from URL
    satellite_host="${SATELLITE_SSH_HOST:-}"
    if [[ -z "${satellite_host}" ]]; then
        satellite_host=$(printf '%s\n' "${SATELLITE_URL}" | sed -E 's|^https?://||;s|[/:].*||')
    fi
    [[ "${satellite_host}" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || exit 1

    # Get source IP when routing to Satellite
    ansible1_ip=$(ssh_exec "ip -4 route get \$(getent ahostsv4 ${satellite_host} | awk 'NR==1 {print \$1}') 2>/dev/null | grep -oP 'src \K[\d.]+'" readonly)
    [[ "${ansible1_ip}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] ||
        { echo "Error: could not resolve the Bastion route to Satellite" >&2; exit 1; }
    echo "  ansible-1 IP: ${ansible1_ip}" >&2

    # Update rulebook with dynamic values
    echo "Preparing rulebook with dynamic values..." >&2
    temp_rulebook=$(mktemp)
    trap 'rm -f "${temp_rulebook}"' EXIT

    # Use portable sed syntax (works on both GNU and BSD sed)
    sed -e "s/__EDA_BIND_HOST__/${ansible1_ip}/" \
        -e "s/__SATELLITE_ORG_ID__/${org_id}/" \
        -e "s/__SATELLITE_CV_ID__/${cv_id}/" \
        "${SCRIPT_DIR}/eda-rulebooks/${EDA_RULEBOOK_FILE}" \
        > "${temp_rulebook}"

    # Check if existing rulebook differs
    if ssh_exec "test -f ${EDA_RULEBOOK_DIR}/${EDA_RULEBOOK_FILE}" readonly 2>/dev/null; then
        echo "⚠ Existing rulebook found on ansible-1" >&2
        if [[ "${DRY_RUN}" != "true" && "${EDA_SETUP_MANAGED:-}" != 1 ]]; then
            read -p "Overwrite existing rulebook? (yes/no): " overwrite
            if [[ "${overwrite}" != "yes" ]]; then
                echo "Deploy cancelled" >&2
                exit 1
            fi
        fi
    fi

    # Upload rulebook
    if [[ "${DRY_RUN}" == "true" ]]; then
        echo "[DRY-RUN] Would upload rulebook to ${EDA_RULEBOOK_DIR}/${EDA_RULEBOOK_FILE}" >&2
        echo "[DRY-RUN] Would set file permissions to 600" >&2
    else
        echo "Uploading rulebook to ansible-1..." >&2
        scp -P "${EDA_SERVER_PORT}" \
            -o BatchMode=yes \
            -o LogLevel=ERROR \
            "${temp_rulebook}" \
            "${EDA_SERVER_USER}@${EDA_SERVER_HOST}:${EDA_RULEBOOK_DIR}/${EDA_RULEBOOK_FILE}" >&2
        ssh_exec "chmod 600 ${EDA_RULEBOOK_DIR}/${EDA_RULEBOOK_FILE}" >&2
    fi

    # Upload management script
    echo "Uploading management script..." >&2
    if [[ -f "${SCRIPT_DIR}/scripts/eda/manage-rulebook.sh" ]]; then
        if [[ "${DRY_RUN}" != "true" ]]; then
            scp -P "${EDA_SERVER_PORT}" \
                -o BatchMode=yes \
                -o LogLevel=ERROR \
                "${SCRIPT_DIR}/scripts/eda/manage-rulebook.sh" \
                "${EDA_SERVER_USER}@${EDA_SERVER_HOST}:${EDA_RULEBOOK_DIR}/manage-rulebook.sh" >&2
            ssh_exec "chmod +x ${EDA_RULEBOOK_DIR}/manage-rulebook.sh" >&2
        else
            echo "[DRY-RUN] Would upload manage-rulebook.sh" >&2
        fi
    else
        echo "Error: scripts/eda/manage-rulebook.sh is missing" >&2
        exit 1
    fi

    echo "" >&2
    echo "✅ Deployment completed successfully" >&2
    echo "" >&2
    echo "Deployed configuration:" >&2
    echo "  Organization ID: ${org_id}" >&2
    echo "  Content View ID: ${cv_id}" >&2
    echo "  Webhook IP: ${ansible1_ip}:${EDA_WEBHOOK_PORT}" >&2
    echo "" >&2
    echo "Next steps:" >&2
    echo "  1. SSH to ansible-1: ssh -p ${EDA_SERVER_PORT} ${EDA_SERVER_USER}@${EDA_SERVER_HOST}" >&2
    echo "  2. Set environment variables:" >&2
    echo "       export AAP_URL='https://your-aap-controller-url'" >&2
    echo "       export AAP_TOKEN='your-aap-oauth-token'" >&2
    echo "       export WEBHOOK_TOKEN='your-webhook-secret-token'" >&2
    echo "  3. Start rulebook: cd ${EDA_RULEBOOK_DIR} && ./manage-rulebook.sh start" >&2
    echo "  4. Configure Satellite Webhook:" >&2
    echo "       URL: http://${ansible1_ip}:${EDA_WEBHOOK_PORT}" >&2
    echo "       Token: (same as WEBHOOK_TOKEN)" >&2

    exit 0
fi

# Unknown mode
echo "Error: Unknown mode: ${MODE}" >&2
echo "Valid modes: precheck, setup, deploy, dry-run" >&2
exit 1
