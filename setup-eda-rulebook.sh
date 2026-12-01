#!/bin/bash
# EDA Rulebook Environment Setup for RHDP
# Sets up OSS ansible-rulebook environment on ansible-1 server

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Default configuration
CONFIG_FILE="${1:-${SCRIPT_DIR}/lightspeed.env}"
MODE="${2:-setup}"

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

# Show usage
show_usage() {
    cat <<EOF
Usage: $(basename "$0") [CONFIG_FILE] [MODE]

Setup OSS ansible-rulebook environment on ansible-1 server.

Arguments:
  CONFIG_FILE    Configuration file (default: lightspeed.env)
  MODE           Operation mode: precheck|setup|deploy (default: setup)

Modes:
  precheck    Check SSH connection, OS version, Python, Java
  setup       Install ansible-rulebook and dependencies
  deploy      Deploy rulebook and management scripts

Examples:
  # Precheck only
  ./$(basename "$0") lightspeed.env precheck

  # Full setup (precheck + setup + deploy)
  ./$(basename "$0") lightspeed.env setup

  # Deploy rulebook only
  ./$(basename "$0") lightspeed.env deploy

Configuration:
  Uses BASTION_USER, BASTION_HOST, BASTION_PORT from lightspeed.env
  (ansible-1 IS the bastion in this environment)

Prerequisites:
  - lightspeed.env with BASTION_* variables
  - SSH key-based authentication to ansible-1
  - sudo access on ansible-1

EOF
    exit 0
}

# Check for help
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

# Execute command on ansible-1 via SSH
# Output: stdout only (errors go to stderr)
ssh_exec() {
    local command="$1"

    ssh -p "${EDA_SERVER_PORT}" \
        -o BatchMode=yes \
        -o LogLevel=ERROR \
        "${EDA_SERVER_USER}@${EDA_SERVER_HOST}" \
        bash -s <<EOF
${command}
EOF
}

# === PRECHECK MODE ===
if [[ "${MODE}" == "precheck" ]]; then
    echo "=== EDA Rulebook Setup Precheck ===" >&2

    echo "Testing SSH connection to ansible-1..." >&2
    if ssh_exec "echo 'SSH OK'" >/dev/null; then
        echo "✓ ansible-1 SSH connection OK" >&2
    else
        echo "✗ Failed to connect to ansible-1" >&2
        exit 1
    fi

    echo "Checking RHEL version..." >&2
    rhel_version=$(ssh_exec "cat /etc/redhat-release")
    echo "  ${rhel_version}" >&2
    if echo "${rhel_version}" | grep -q "release 9"; then
        echo "✓ RHEL 9 detected" >&2
    else
        echo "⚠ Expected RHEL 9, got: ${rhel_version}" >&2
    fi

    echo "Checking Python 3.11..." >&2
    python_version=$(ssh_exec "python3.11 --version 2>&1 || echo 'Not found'")
    echo "  ${python_version}" >&2
    if echo "${python_version}" | grep -q "Python 3.11"; then
        echo "✓ Python 3.11 available" >&2
    else
        echo "✗ Python 3.11 not found" >&2
        exit 1
    fi

    echo "Checking Java 17..." >&2
    java_version=$(ssh_exec "java -version 2>&1 | head -1 || echo 'Not found'")
    echo "  ${java_version}" >&2
    if echo "${java_version}" | grep -q "17"; then
        echo "✓ Java 17 available" >&2
    else
        echo "⚠ Java 17 not found (required for ansible-rulebook)" >&2
    fi

    echo "Checking existing EDA environment..." >&2
    if ssh_exec "test -d ${EDA_VENV_PATH}"; then
        echo "⚠ EDA virtual environment already exists: ${EDA_VENV_PATH}" >&2
        echo "  Existing installation will be preserved" >&2
    else
        echo "✓ No existing EDA environment (clean install)" >&2
    fi

    echo "Checking ansible-rulebook process..." >&2
    if ssh_exec "pgrep -f ansible-rulebook >/dev/null 2>&1"; then
        echo "⚠ ansible-rulebook is currently running" >&2
        echo "  Existing process will NOT be stopped automatically" >&2
    else
        echo "✓ ansible-rulebook not running" >&2
    fi

    echo "" >&2
    echo "✅ Precheck completed" >&2
    exit 0
fi

# === SETUP MODE ===
if [[ "${MODE}" == "setup" ]]; then
    echo "=== EDA Rulebook Setup ===" >&2

    # Run precheck first
    echo "Running precheck..." >&2
    "$0" "${CONFIG_FILE}" precheck || exit 1

    echo "" >&2
    echo "Installing ansible-rulebook and dependencies..." >&2

    # Install OS packages
    echo "Installing OS packages (python3.11, pip, java-17)..." >&2
    ssh_exec "sudo dnf install -y python3.11 python3.11-pip java-17-openjdk-devel" >&2

    # Create directory structure
    echo "Creating EDA directory structure..." >&2
    ssh_exec "mkdir -p ${EDA_RULEBOOK_DIR}/collections" >&2

    # Create Python virtual environment
    echo "Creating Python virtual environment..." >&2
    ssh_exec "python3.11 -m venv ${EDA_VENV_PATH}" >&2

    # Install ansible-core
    echo "Installing ansible-core ${ANSIBLE_CORE_VERSION}..." >&2
    ssh_exec "${EDA_VENV_PATH}/bin/pip install --upgrade pip setuptools wheel" >&2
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
    ansible_version=$(ssh_exec "${EDA_VENV_PATH}/bin/ansible --version | head -1")
    rulebook_version=$(ssh_exec "${EDA_VENV_PATH}/bin/ansible-rulebook --version | head -1")
    java_home=$(ssh_exec "dirname \$(dirname \$(readlink -f \$(which java)))")

    echo "  ansible-core: ${ansible_version}" >&2
    echo "  ansible-rulebook: ${rulebook_version}" >&2
    echo "  JAVA_HOME: ${java_home}" >&2

    echo "" >&2
    echo "✅ Setup completed successfully" >&2
    echo "" >&2
    echo "Next steps:" >&2
    echo "  1. Deploy rulebook: $0 ${CONFIG_FILE} deploy" >&2
    echo "  2. Configure AAP Token and Webhook Token" >&2
    echo "  3. Start rulebook: scripts/eda/manage-rulebook.sh start" >&2

    exit 0
fi

# === DEPLOY MODE ===
if [[ "${MODE}" == "deploy" ]]; then
    echo "=== Deploy EDA Rulebook ===" >&2

    # Check if rulebook source exists
    if [[ ! -f "${SCRIPT_DIR}/eda-rulebooks/${EDA_RULEBOOK_FILE}" ]]; then
        echo "Error: Rulebook not found: ${SCRIPT_DIR}/eda-rulebooks/${EDA_RULEBOOK_FILE}" >&2
        exit 1
    fi

    # Get ansible-1 internal IP address
    echo "Detecting ansible-1 internal IP address..." >&2
    ansible1_ip=$(ssh_exec "hostname -I | awk '{print \$1}'")
    echo "  ansible-1 IP: ${ansible1_ip}" >&2

    # Update rulebook with ansible-1 IP
    echo "Preparing rulebook with ansible-1 IP..." >&2
    sed "s/host: [0-9.]\+/host: ${ansible1_ip}/" \
        "${SCRIPT_DIR}/eda-rulebooks/${EDA_RULEBOOK_FILE}" > /tmp/satellite-promote.yml.tmp

    # Upload rulebook
    echo "Uploading rulebook to ansible-1..." >&2
    scp -P "${EDA_SERVER_PORT}" \
        -o BatchMode=yes \
        -o LogLevel=ERROR \
        /tmp/satellite-promote.yml.tmp \
        "${EDA_SERVER_USER}@${EDA_SERVER_HOST}:${EDA_RULEBOOK_DIR}/${EDA_RULEBOOK_FILE}" >&2
    rm /tmp/satellite-promote.yml.tmp

    # Upload management script
    echo "Uploading management script..." >&2
    if [[ -f "${SCRIPT_DIR}/scripts/eda/manage-rulebook.sh" ]]; then
        scp -P "${EDA_SERVER_PORT}" \
            -o BatchMode=yes \
            -o LogLevel=ERROR \
            "${SCRIPT_DIR}/scripts/eda/manage-rulebook.sh" \
            "${EDA_SERVER_USER}@${EDA_SERVER_HOST}:${EDA_RULEBOOK_DIR}/manage-rulebook.sh" >&2
        ssh_exec "chmod +x ${EDA_RULEBOOK_DIR}/manage-rulebook.sh" >&2
    fi

    echo "" >&2
    echo "✅ Deployment completed successfully" >&2
    echo "" >&2
    echo "Deployed files:" >&2
    echo "  ${EDA_RULEBOOK_DIR}/${EDA_RULEBOOK_FILE}" >&2
    echo "  ${EDA_RULEBOOK_DIR}/manage-rulebook.sh" >&2
    echo "" >&2
    echo "Next steps:" >&2
    echo "  1. SSH to ansible-1: ssh -p ${EDA_SERVER_PORT} ${EDA_SERVER_USER}@${EDA_SERVER_HOST}" >&2
    echo "  2. Set environment variables:" >&2
    echo "       export AAP_URL='https://your-aap-server'" >&2
    echo "       export AAP_TOKEN='your-aap-oauth-token'" >&2
    echo "       export WEBHOOK_TOKEN='your-webhook-token'" >&2
    echo "  3. Start rulebook: cd ${EDA_RULEBOOK_DIR} && ./manage-rulebook.sh start" >&2

    exit 0
fi

# Unknown mode
echo "Error: Unknown mode: ${MODE}" >&2
echo "Valid modes: precheck, setup, deploy" >&2
exit 1
