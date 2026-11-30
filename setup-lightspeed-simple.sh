#!/bin/bash
# Lightspeed on-premises Simple Setup for RHDP
# Based on verified manual procedures from docs/lightspeed-setup.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Default configuration
CONFIG_FILE="${1:-${SCRIPT_DIR}/lightspeed.env}"
MODE="${2:-setup}"

# Show usage
show_usage() {
    cat <<EOF
Usage: $(basename "$0") [CONFIG_FILE] [MODE]

Simple Lightspeed on-premises setup for RHDP environments.

Arguments:
  CONFIG_FILE    Configuration file (default: lightspeed.env)
  MODE           Operation mode: setup|precheck (default: setup)

Examples:
  # Precheck only (SSH, sudo, Satellite version, resources)
  ./$(basename "$0") lightspeed.env precheck

  # Full setup
  ./$(basename "$0") lightspeed.env setup
  ./$(basename "$0")  # Same as above with default config

Configuration file must define:
  BASTION_USER, BASTION_HOST, BASTION_PORT
  SATELLITE_USER, SATELLITE_HOST
  NODE1_USER, NODE1_HOST, NODE1_HOSTNAME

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
for var in BASTION_USER BASTION_HOST BASTION_PORT SATELLITE_USER SATELLITE_HOST NODE1_USER NODE1_HOST NODE1_HOSTNAME; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable ${var} not set in ${CONFIG_FILE}" >&2
        exit 1
    fi
done

# Execute command on remote host via bastion
# Output: stdout only (errors go to stderr)
# Uses stdin to pass script to avoid quoting issues with awk, grep, variables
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

# === PRECHECK MODE ===
if [[ "${MODE}" == "precheck" ]]; then
    echo "=== Lightspeed Setup Precheck ===" >&2

    echo "Testing SSH connection to Satellite..." >&2
    if ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "echo 'SSH OK'" >/dev/null; then
        echo "✓ Satellite SSH connection OK" >&2
    else
        echo "✗ Failed to connect to Satellite" >&2
        exit 1
    fi

    echo "Testing SSH connection to node1..." >&2
    if ssh_exec "${NODE1_USER}" "${NODE1_HOST}" "echo 'SSH OK'" >/dev/null; then
        echo "✓ node1 SSH connection OK" >&2
    else
        echo "✗ Failed to connect to node1" >&2
        exit 1
    fi

    echo "Checking sudo permission on Satellite..." >&2
    if ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "id -u" | grep -q "^0$"; then
        echo "✓ Satellite sudo OK" >&2
    else
        echo "✗ Satellite sudo failed" >&2
        exit 1
    fi

    echo "Checking Satellite version..." >&2
    sat_version=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "rpm -q satellite --qf '%{VERSION}'")
    if [[ -z "${sat_version}" ]]; then
        echo "✗ Failed to get Satellite version" >&2
        exit 1
    fi
    echo "✓ Satellite version: ${sat_version}" >&2

    echo "Checking system resources..." >&2
    cpu_count=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "nproc")
    mem_total=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "free -h | awk '/^Mem:/ {print \$2}'")
    disk_free=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "df -h / | awk 'NR==2 {print \$4}'")

    if [[ -z "${cpu_count}" ]] || [[ -z "${mem_total}" ]] || [[ -z "${disk_free}" ]]; then
        echo "✗ Failed to get system resources" >&2
        exit 1
    fi
    echo "✓ Resources: CPU:${cpu_count} MEM:${mem_total} DISK:${disk_free}" >&2

    echo "Checking Podman network backend..." >&2
    backend=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "podman info --format='{{.Host.NetworkBackend}}'")
    if [[ "${backend}" == "netavark" ]]; then
        echo "✓ Podman network backend: ${backend}" >&2
    else
        echo "✗ Podman network backend is ${backend} (expected: netavark)" >&2
        exit 1
    fi

    echo "" >&2
    echo "=== Precheck Complete ===" >&2
    echo "All checks passed. Ready for setup." >&2
    exit 0
fi

# === SETUP MODE ===
if [[ "${MODE}" != "setup" ]]; then
    echo "Error: Invalid mode '${MODE}'. Use 'setup' or 'precheck'" >&2
    exit 1
fi

echo "=== Lightspeed on-premises Simple Setup ===" >&2
echo "" >&2

# Phase 1: DNS Setup
echo "=== Phase 1: DNS Setup ===" >&2
echo "Checking DNS resolution..." >&2

dns_result=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
    FQDN=\$(hostname -f)
    PRIMARY_IP=\$(hostname -I | awk '{print \$1}')
    RESOLVED_IP=\$(getent ahostsv4 \${FQDN} | awk '{print \$1}' | head -1)

    if [[ \"\${PRIMARY_IP}\" == \"\${RESOLVED_IP}\" ]]; then
        echo 'DNS_OK'
    else
        echo \"MISMATCH:\${FQDN}:\${PRIMARY_IP}:\${RESOLVED_IP}\"
    fi
")

if [[ "${dns_result}" == "DNS_OK" ]]; then
    echo "✓ DNS resolution is correct" >&2
else
    echo "DNS mismatch detected, updating /etc/hosts..." >&2

    ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        FQDN=\$(hostname -f)
        IP=\$(hostname -I | awk '{print \$1}')

        # Backup /etc/hosts
        cp -p /etc/hosts /etc/hosts.backup.\$(date +%Y%m%d_%H%M%S)

        # Check if entry already exists
        if ! grep -q \"^\${IP}[[:space:]]\+\${FQDN}\" /etc/hosts; then
            echo \"\${IP} \${FQDN}\" >> /etc/hosts
            echo \"Added: \${IP} \${FQDN}\"
        else
            echo \"Entry already exists\"
        fi

        # Verify with IPv4
        VERIFIED_IP=\$(getent ahostsv4 \${FQDN} | awk '{print \$1}' | head -1)
        if [[ \"\${IP}\" == \"\${VERIFIED_IP}\" ]]; then
            echo \"Verified: \${IP} \${FQDN}\"
        else
            echo \"Warning: Expected \${IP}, got \${VERIFIED_IP}\"
            exit 1
        fi
    "

    echo "✓ DNS configuration updated" >&2
fi

echo "" >&2

# Phase 2: Registry Authentication
echo "=== Phase 2: Registry Authentication ===" >&2
echo "Checking Red Hat Registry authentication..." >&2

auth_check=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
    if podman pull --authfile /etc/foreman/registry-auth.json \
       registry.redhat.io/satellite/iop-vulnerability-engine-rhel9:6.18 >/dev/null 2>&1; then
        podman rmi registry.redhat.io/satellite/iop-vulnerability-engine-rhel9:6.18 >/dev/null 2>&1
        echo 'AUTH_OK'
    else
        echo 'AUTH_REQUIRED'
    fi
" 2>/dev/null || echo "AUTH_REQUIRED")

if [[ "${auth_check}" == "AUTH_OK" ]]; then
    echo "✓ Registry authentication is valid" >&2
else
    echo "Registry authentication required" >&2
    echo "Please enter your Red Hat Registry credentials" >&2

    # Prompt for credentials (not logged)
    read -r -p "Username: " rh_username
    read -r -s -p "Password: " rh_password
    echo "" >&2

    # Login on Satellite using stdin to avoid password in command line
    ssh -p "${BASTION_PORT}" \
        -o BatchMode=yes \
        -o LogLevel=ERROR \
        "${BASTION_USER}@${BASTION_HOST}" \
        bash -s <<EOF
ssh -o BatchMode=yes -o LogLevel=ERROR "${SATELLITE_USER}@${SATELLITE_HOST}" 'sudo -n bash -s' <<'REMOTE_END'
mkdir -p /etc/foreman
echo '${rh_password}' | podman login --authfile /etc/foreman/registry-auth.json --username '${rh_username}' --password-stdin registry.redhat.io
chmod 600 /etc/foreman/registry-auth.json
REMOTE_END
EOF

    if [[ $? -eq 0 ]]; then
        echo "✓ Registry authentication configured" >&2
    else
        echo "✗ Registry authentication failed" >&2
        exit 1
    fi
fi

echo "" >&2

# Phase 3: Install Lightspeed
echo "=== Phase 3: Install Lightspeed on-premises ===" >&2
echo "Checking IoP installation status..." >&2

iop_status=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
    container_count=\$(podman ps --filter 'label=com.redhat.component' --format '{{.Names}}' | { grep iop || true; } | wc -l)
    if [[ \${container_count} -ge 7 ]]; then
        echo 'INSTALLED'
    else
        echo \"PARTIAL:\${container_count}\"
    fi
")

if [[ "${iop_status}" == "INSTALLED" ]]; then
    echo "✓ Lightspeed is already installed and running" >&2
else
    echo "Installing Lightspeed (this may take 5-10 minutes)..." >&2

    ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        satellite-installer --enable-iop
    "

    echo "✓ Lightspeed installation completed" >&2

    # Verify containers are running
    echo "Verifying IoP containers..." >&2
    container_list=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        podman ps --filter 'label=com.redhat.component' --format '{{.Names}}' | grep iop
    ")
    echo "${container_list}" | while read -r container; do
        echo "  - ${container}" >&2
    done
fi

echo "" >&2

# Phase 4: Sync Vulnerability Data
echo "=== Phase 4: Sync Vulnerability Data ===" >&2

# Start CVE map download service
echo "Starting CVE map download..." >&2
ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
    systemctl start iop-cvemap-download.service
"

# Wait for CVE map download to complete
echo "Waiting for CVE map download (max 2 minutes)..." >&2
max_wait=120
elapsed=0
while (( elapsed < max_wait )); do
    service_status=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "systemctl is-active iop-cvemap-download.service 2>/dev/null || true")
    if [[ "${service_status}" == "inactive" ]] || [[ "${service_status}" == "failed" ]]; then
        if [[ "${service_status}" == "failed" ]]; then
            echo "⚠ CVE map download service failed, continuing..." >&2
        else
            echo "✓ CVE map download completed" >&2
        fi
        break
    fi
    sleep 5
    elapsed=$((elapsed + 5))
done

if (( elapsed >= max_wait )); then
    echo "⚠ CVE map download still running after ${max_wait}s, continuing..." >&2
fi

# Start VMaaS sync service
echo "Starting VMaaS vulnerability sync..." >&2
ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
    systemctl start iop-service-vuln-vmaas-sync.service
"

# Wait for VMaaS sync to complete
echo "Waiting for VMaaS sync (max 5 minutes)..." >&2
max_wait=300
elapsed=0
sync_completed=false

while (( elapsed < max_wait )); do
    service_status=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "systemctl is-active iop-service-vuln-vmaas-sync.service 2>/dev/null || true")

    if [[ "${service_status}" == "inactive" ]] || [[ "${service_status}" == "failed" ]]; then
        # Check exit status
        exit_code=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "systemctl show -p ExecMainStatus iop-service-vuln-vmaas-sync.service --value 2>/dev/null || echo 'unknown'")

        if [[ "${exit_code}" == "0" ]]; then
            echo "✓ VMaaS sync completed successfully" >&2
            sync_completed=true
        elif [[ "${service_status}" == "failed" ]]; then
            echo "✗ VMaaS sync failed (exit: ${exit_code})" >&2
        else
            echo "✓ VMaaS sync finished (exit: ${exit_code})" >&2
            sync_completed=true
        fi
        break
    fi

    sleep 10
    elapsed=$((elapsed + 10))
done

if ! ${sync_completed} && (( elapsed >= max_wait )); then
    echo "⚠ VMaaS sync timeout after ${max_wait}s, continuing..." >&2
fi

echo "" >&2

# Phase 5: Setup Insights Client on node1
echo "=== Phase 5: Setup Insights Client on node1 ===" >&2

# Set Satellite host parameter
echo "Configuring Satellite host parameter..." >&2
ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
    # Set parameter (try with --parameter-type first, fallback without)
    if ! hammer host set-parameter \
        --host ${NODE1_HOSTNAME} \
        --name host_registration_insights \
        --parameter-type boolean \
        --value true 2>/dev/null; then
        hammer host set-parameter \
            --host ${NODE1_HOSTNAME} \
            --name host_registration_insights \
            --value true
    fi
"
echo "✓ Host parameter configured" >&2

# Check if insights-client is installed
echo "Checking insights-client on node1..." >&2
if ssh_exec "${NODE1_USER}" "${NODE1_HOST}" "rpm -q insights-client >/dev/null 2>&1"; then
    installed=$(ssh_exec "${NODE1_USER}" "${NODE1_HOST}" "rpm -q insights-client")
    echo "✓ insights-client already installed: ${installed}" >&2
else
    echo "Installing insights-client..." >&2
    ssh_exec "${NODE1_USER}" "${NODE1_HOST}" "yum install -y insights-client"
    echo "✓ insights-client installed" >&2
fi

# Check registration status
echo "Checking Insights registration..." >&2
reg_status=$(ssh_exec "${NODE1_USER}" "${NODE1_HOST}" "insights-client --status 2>&1 | head -3" || echo "unknown")

if echo "${reg_status}" | grep -q "System is registered"; then
    echo "✓ Already registered to Insights" >&2
else
    echo "Registering to Insights via Satellite..." >&2
    ssh_exec "${NODE1_USER}" "${NODE1_HOST}" "insights-client --register"
    echo "✓ Insights registration completed" >&2
fi

# Send initial data
echo "Sending data to Insights..." >&2
ssh_exec "${NODE1_USER}" "${NODE1_HOST}" "insights-client"
echo "✓ Initial Insights data sent" >&2

echo "" >&2

# Final Verification
echo "=== Final Verification ===" >&2

echo "Checking IoP services..." >&2
iop_containers=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
    podman ps --filter 'label=com.redhat.component' --format '{{.Names}}' | grep -c iop
")
echo "✓ IoP containers running: ${iop_containers}" >&2

echo "Checking Insights Client status..." >&2
insights_status=$(ssh_exec "${NODE1_USER}" "${NODE1_HOST}" "
    insights-client --status 2>&1 | head -3
")
echo "${insights_status}" >&2

echo "" >&2
echo "=== Setup Complete ===" >&2
echo "" >&2
echo "Next steps:" >&2
echo "1. Wait 5-10 minutes for vulnerability data processing" >&2
echo "2. Test vulnerability reporting:" >&2
echo "   python3 satellite_vulnerability.py --top 10" >&2
echo "" >&2
