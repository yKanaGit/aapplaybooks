#!/bin/bash
# Lightspeed on-premises Simple Setup for RHDP
# Based on verified manual procedures from docs/lightspeed-setup.md

set +x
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
  MODE           Operation mode: setup|hosts|precheck|verify (default: setup)

Examples:
  # Precheck only (SSH, sudo, Satellite version, resources)
  ./$(basename "$0") lightspeed.env precheck

  # Full setup (all phases)
  ./$(basename "$0") lightspeed.env setup
  ./$(basename "$0")  # Same as above with default config

  # Hosts-only mode (Phase 5 and verification only)
  # Use when Lightspeed is installed and vulnerability data is synced
  ./$(basename "$0") lightspeed.env hosts

Configuration file must define:
  BASTION_USER, BASTION_HOST, BASTION_PORT
  SATELLITE_USER, SATELLITE_HOST
  NODE1_USER, NODE1_HOST, NODE1_HOSTNAME (or INSIGHTS_* variables)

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
for var in BASTION_USER BASTION_HOST BASTION_PORT SATELLITE_USER SATELLITE_HOST; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable ${var} not set in ${CONFIG_FILE}" >&2
        exit 1
    fi
done

# Backward compatibility: Use INSIGHTS_* variables if set, otherwise fall back to NODE1_*
if [[ -z "${INSIGHTS_INSTALL_HOSTS:-}" ]]; then
    # Legacy mode: Use NODE1_* variables
    if [[ -z "${NODE1_USER:-}" ]] || [[ -z "${NODE1_HOST:-}" ]] || [[ -z "${NODE1_HOSTNAME:-}" ]]; then
        echo "Error: Either INSIGHTS_* or NODE1_* variables must be set in ${CONFIG_FILE}" >&2
        exit 1
    fi
    INSIGHTS_INSTALL_HOSTS="node1"
    INSIGHTS_REGISTER_HOSTS="node1"
    INSIGHTS_SSH_USER="${NODE1_USER}"
    # Extract domain from NODE1_HOSTNAME
    INSIGHTS_HOST_DOMAIN="${NODE1_HOSTNAME#*.}"
    echo "Using legacy NODE1_* configuration (single host mode)" >&2
else
    # Validate Insights configuration
    if [[ -z "${INSIGHTS_SSH_USER:-}" ]] || [[ -z "${INSIGHTS_HOST_DOMAIN:-}" ]]; then
        echo "Error: INSIGHTS_SSH_USER and INSIGHTS_HOST_DOMAIN must be set when using INSIGHTS_INSTALL_HOSTS" >&2
        exit 1
    fi

    # Set default for INSIGHTS_REGISTER_HOSTS if not specified
    INSIGHTS_REGISTER_HOSTS="${INSIGHTS_REGISTER_HOSTS:-${INSIGHTS_INSTALL_HOSTS}}"

    # Validate that all register hosts are in install hosts
    for reg_host in ${INSIGHTS_REGISTER_HOSTS}; do
        found=false
        for inst_host in ${INSIGHTS_INSTALL_HOSTS}; do
            if [[ "${reg_host}" == "${inst_host}" ]]; then
                found=true
                break
            fi
        done
        if ! ${found}; then
            echo "Error: Register host '${reg_host}' is not in INSIGHTS_INSTALL_HOSTS" >&2
            exit 1
        fi
    done

    echo "Using multi-host Insights configuration:" >&2
    echo "  Install: ${INSIGHTS_INSTALL_HOSTS}" >&2
    echo "  Register: ${INSIGHTS_REGISTER_HOSTS}" >&2
fi

# Execute command on remote host via bastion
# Output: stdout only (errors go to stderr)
# Uses stdin to pass script to avoid quoting issues with awk, grep, variables
ssh_exec() {
    local target_user="$1"
    local target_host="$2"
    local command="$3"
    local read_only_options=
    if [[ "${MODE}" == verify ]]; then
        read_only_options='-o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o CheckHostIP=no -o ControlPath=none'
    fi

    ssh -p "${BASTION_PORT}" \
        -o BatchMode=yes \
        -o LogLevel=ERROR \
        ${read_only_options} \
        "${BASTION_USER}@${BASTION_HOST}" \
        bash -s <<EOF
ssh -o BatchMode=yes -o LogLevel=ERROR ${read_only_options} "${target_user}@${target_host}" 'sudo -n bash -s' <<'REMOTE_END'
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

    echo "Testing SSH connection to managed hosts..." >&2
    for host in ${INSIGHTS_INSTALL_HOSTS}; do
        if ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "echo 'SSH OK'" >/dev/null; then
            echo "✓ ${host} SSH connection OK" >&2
        else
            echo "✗ Failed to connect to ${host}" >&2
            exit 1
        fi
    done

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

# === HOSTS MODE ===
if [[ "${MODE}" == hosts || "${MODE}" == verify ]]; then
    echo "=== Verify Lightspeed and VMaaS sync ===" >&2
    echo "Verifying Lightspeed installation and vulnerability data sync..." >&2
    echo "" >&2

    # Check IoP installation
    iop_status=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        container_count=\$(podman ps --filter 'label=com.redhat.component' --format '{{.Names}}' | { grep iop || true; } | wc -l)
        echo \${container_count}
    ")
    iop_status=$(echo "${iop_status}" | tr -d ' ')

    if [[ ! "${iop_status}" =~ ^[0-9]+$ || "${iop_status}" -lt 7 ]]; then
        echo "✗ Lightspeed is not fully installed (found ${iop_status} containers, expected >= 7)" >&2
        echo "Run with 'setup' mode first to install Lightspeed" >&2
        exit 1
    fi
    echo "✓ Lightspeed is installed (${iop_status} containers running)" >&2

    # Check vulnerability data sync using systemctl and journalctl
    echo "Checking VMaaS sync history..." >&2
    sync_status=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        # Get service status
        result=\$(systemctl show -p Result iop-service-vuln-vmaas-sync.service --value 2>/dev/null || echo 'unknown')
        exit_code=\$(systemctl show -p ExecMainStatus iop-service-vuln-vmaas-sync.service --value 2>/dev/null || echo 'unknown')
        active_state=\$(systemctl show -p ActiveState iop-service-vuln-vmaas-sync.service --value 2>/dev/null || echo 'unknown')
        last_exec=\$(systemctl show -p ExecMainStartTimestamp iop-service-vuln-vmaas-sync.service --value 2>/dev/null || echo '')

        echo \"RESULT:\${result}:EXIT:\${exit_code}:STATE:\${active_state}:TIME:\${last_exec}\"
    ")

    # Parse sync status
    result=$(echo "${sync_status}" | sed 's/RESULT:\([^:]*\).*/\1/')
    exit_code=$(echo "${sync_status}" | sed 's/.*EXIT:\([^:]*\).*/\1/')
    active_state=$(echo "${sync_status}" | sed 's/.*STATE:\([^:]*\).*/\1/')
    last_exec=$(echo "${sync_status}" | sed 's/.*TIME:\(.*\)/\1/')

    # Validate service state
    if [[ "${result}" != "success" ]] || [[ "${exit_code}" != "0" ]] || [[ "${active_state}" != "inactive" ]] || [[ -z "${last_exec}" ]]; then
        echo "✗ VMaaS sync has not completed successfully" >&2
        echo "Result: ${result}, Exit code: ${exit_code}, State: ${active_state}" >&2
        echo "Last execution: ${last_exec}" >&2
        echo "Run with 'setup' mode first to sync vulnerability data" >&2
        exit 1
    fi

    # Get sync results from journal logs (filtered by last execution time)
    echo "Retrieving sync results from logs..." >&2
    sync_results=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        # Get logs since last execution
        logs=\$(journalctl -u iop-service-vuln-vmaas-sync.service --since '${last_exec}' --no-pager 2>/dev/null || echo '')

        # Extract CVE count: Fetched X CVEs from VMaaS
        cve_count=\$(echo \"\${logs}\" | grep -o 'Fetched [0-9]\\+ CVEs from VMaaS' | tail -1 | grep -o '[0-9]\\+' || echo '0')

        # Extract repository count: Fetched X repos
        repo_count=\$(echo \"\${logs}\" | grep -o 'Fetched [0-9]\\+ repos' | tail -1 | grep -o '[0-9]\\+' || echo '0')

        # Check for completion markers
        has_metadata=\$(echo \"\${logs}\" | grep 'Finished syncing CVE metadata' | wc -l)
        has_finished=\$(echo \"\${logs}\" | grep 'VMaaS sync finished' | wc -l)

        echo \"CVE:\${cve_count}:REPO:\${repo_count}:META:\${has_metadata}:FIN:\${has_finished}\"
    " 2>/dev/null || echo "CVE:0:REPO:0:META:0:FIN:0")

    cve_count=$(echo "${sync_results}" | sed 's/CVE:\([0-9]*\).*/\1/')
    repo_count=$(echo "${sync_results}" | sed 's/.*REPO:\([0-9]*\).*/\1/')
    has_metadata=$(echo "${sync_results}" | sed 's/.*META:\([0-9]*\).*/\1/')
    has_finished=$(echo "${sync_results}" | sed 's/.*FIN:\([0-9]*\)/\1/')

    # Validate sync completion
    if [[ ! "${cve_count}" =~ ^[1-9][0-9]*$ || ! "${has_metadata}" =~ ^[1-9][0-9]*$ ||
          ! "${has_finished}" =~ ^[1-9][0-9]*$ ]]; then
        echo "✗ Sync completion validation failed" >&2
        echo "CVEs: ${cve_count}, Metadata: ${has_metadata}, Finished: ${has_finished}" >&2
        echo "Run with 'setup' mode first to sync vulnerability data" >&2
        exit 1
    fi

    echo "✓ Vulnerability data sync completed:" >&2
    echo "  - CVEs: ${cve_count}" >&2
    echo "  - Repositories: ${repo_count} (may be 0 for differential sync)" >&2
    echo "  - Last execution: ${last_exec}" >&2
    echo "" >&2

    if [[ "${MODE}" == verify ]]; then
        for host in ${INSIGHTS_INSTALL_HOSTS}; do
            ssh_exec "${INSIGHTS_SSH_USER}" "${host}" 'rpm -q insights-client'
        done
        for host in ${INSIGHTS_REGISTER_HOSTS}; do
            ssh_exec "${INSIGHTS_SSH_USER}" "${host}" \
                'test -f /etc/insights-client/.registered && test ! -f /etc/insights-client/.unregistered' ||
                { echo "✗ Insights registration missing on ${host}" >&2; exit 1; }
        done
        exit 0
    fi
fi

# === SETUP MODE ===
if [[ "${MODE}" != "setup" ]] && [[ "${MODE}" != "hosts" ]]; then
    echo "Error: Invalid mode '${MODE}'. Use 'setup', 'hosts', 'precheck', or 'verify'" >&2
    exit 1
fi

if [[ "${MODE}" == "setup" ]]; then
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

    rh_username="${REGISTRY_USERNAME:-}"
    rh_password="${REGISTRY_PASSWORD:-}"
    if [[ -z "${rh_username}" || -z "${rh_password}" ]]; then
        if [[ "${LIGHTSPEED_NONINTERACTIVE:-}" == 1 ]]; then
            echo "Error: supply Red Hat Registry credentials during setup or preconfigure registry authentication." >&2
            exit 1
        fi
        read -r -p "Username: " rh_username
        IFS= read -r -s -p "Password: " rh_password
        echo "" >&2
    fi

    # Login on Satellite using stdin to avoid password in command line
    if ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
set -euo pipefail
umask 077
mkdir -p /etc/foreman
printf '%s\\n' $(printf '%q' "${rh_password}") | podman login --authfile /etc/foreman/registry-auth.json --username $(printf '%q' "${rh_username}") --password-stdin registry.redhat.io 2>/dev/null
chmod 600 /etc/foreman/registry-auth.json
"; then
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

fi  # End of setup mode (Phase 1-3)

# Phase 4: Sync Vulnerability Data (for setup mode only)
if [[ "${MODE}" == "setup" ]]; then
    echo "=== Phase 4: Sync Vulnerability Data ===" >&2
    echo "" >&2

    # Step 1: Check for existing reposcan task
    echo "Checking for existing reposcan tasks..." >&2
    reposcan_check=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        # Check podman logs for recent reposcan task activity
        # Note: iop-service-vmaas-reposcan.service is a persistent service (always running)
        recent_logs=\$(podman logs --since 10m iop-service-vuln-vmaas-reposcan 2>/dev/null || echo '')

        # Check if a task is in progress
        if echo \"\${recent_logs}\" | grep -q 'Another task already in progress'; then
            echo 'TASK_IN_PROGRESS'
        # Check if task just finished
        elif echo \"\${recent_logs}\" | grep -q 'task finished'; then
            echo 'TASK_COMPLETED'
        else
            echo 'IDLE'
        fi
    " 2>/dev/null || echo "UNKNOWN")

    if [[ "${reposcan_check}" == "TASK_IN_PROGRESS" ]]; then
        echo "⚠ Reposcan task is in progress. Waiting for completion..." >&2
        echo "This may take 5-10 minutes. Checking every 30 seconds..." >&2

        # Wait for reposcan task to complete
        max_wait=600
        elapsed=0
        while (( elapsed < max_wait )); do
            check=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
                recent_logs=\$(podman logs --since 2m iop-service-vuln-vmaas-reposcan 2>/dev/null || echo '')
                if echo \"\${recent_logs}\" | grep -q 'task finished'; then
                    echo 'FINISHED'
                elif echo \"\${recent_logs}\" | grep -q 'Another task already in progress'; then
                    echo 'IN_PROGRESS'
                else
                    echo 'UNKNOWN'
                fi
            " 2>/dev/null || echo "UNKNOWN")

            if [[ "${check}" == "FINISHED" ]]; then
                echo "✓ Reposcan task completed" >&2
                break
            fi

            sleep 30
            elapsed=$((elapsed + 30))
            echo "  Still waiting... (${elapsed}s / ${max_wait}s)" >&2
        done

        if (( elapsed >= max_wait )); then
            echo "⚠ Reposcan task timeout after ${max_wait}s" >&2
            echo "Proceeding anyway, but sync may fail with HTTP 429..." >&2
        fi

        # Wait for DB changes to be reflected
        echo "Waiting for database changes to settle (30s)..." >&2
        sleep 30
    else
        echo "✓ No active reposcan task detected" >&2
    fi
    echo "" >&2

    # Step 2: CVE map download
    echo "Starting CVE map download..." >&2
    cvemap_unit=iop-cvemap-download.service
    if ! cvemap_result=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "systemctl start ${cvemap_unit}" 2>&1); then
        echo "✗ CVE map download service failed to start" >&2
        echo "Error: ${cvemap_result}" >&2
        exit 1
    fi

    # Wait for CVE map download to complete
    echo "Waiting for CVE map download (max 3 minutes)..." >&2
    max_wait=180
    elapsed=0
    while (( elapsed < max_wait )); do
        if ! service_status=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" \
            "systemctl show -p ActiveState --value ${cvemap_unit}"); then
            echo "✗ Could not read ActiveState for ${cvemap_unit}" >&2
            exit 1
        fi

        if [[ "${service_status}" == "inactive" || "${service_status}" == "failed" ]]; then
            if ! status_info=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" \
                "systemctl show -p Result -p ExecMainStatus ${cvemap_unit}"); then
                echo "✗ Could not read Result and ExecMainStatus for ${cvemap_unit}" >&2
                exit 1
            fi
            result=$(sed -n 's/^Result=//p' <<< "${status_info}")
            exit_code=$(sed -n 's/^ExecMainStatus=//p' <<< "${status_info}")
            if [[ "${service_status}" == "inactive" && "${result}" == "success" && "${exit_code}" == "0" ]]; then
                echo "✓ CVE map download completed" >&2
                break
            else
                echo "✗ CVE map download failed (ActiveState=${service_status}, Result=${result}, ExecMainStatus=${exit_code})" >&2
                exit 1
            fi
        fi

        sleep 5
        elapsed=$((elapsed + 5))
    done

    if (( elapsed >= max_wait )); then
        echo "✗ CVE map download timeout after ${max_wait}s" >&2
        exit 1
    fi
    echo "" >&2

    # Step 3: VMaaS reposcan sync
    echo "Starting VMaaS reposcan..." >&2

    # Record start time to avoid reading old logs
    sync_start_time=$(date +%s)

    sync_result=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        systemctl start iop-service-vuln-vmaas-sync.service 2>&1
    " 2>&1 || echo "START_FAILED")

    if echo "${sync_result}" | grep -qi "Another task already in progress"; then
        echo "⚠ HTTP 429: Another reposcan task is in progress" >&2
        echo "Waiting for existing task to complete..." >&2

        # Wait for existing task
        max_wait=600
        elapsed=0
        while (( elapsed < max_wait )); do
            # Try to start again
            retry_result=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
                systemctl start iop-service-vuln-vmaas-sync.service 2>&1
            " 2>&1 || echo "RETRY_FAILED")

            if ! echo "${retry_result}" | grep -qi "Another task already in progress"; then
                echo "✓ Reposcan sync started successfully" >&2
                break
            fi

            sleep 30
            elapsed=$((elapsed + 30))
            echo "  Still waiting for existing task... (${elapsed}s / ${max_wait}s)" >&2
        done

        if (( elapsed >= max_wait )); then
            echo "✗ Failed to start reposcan sync: existing task did not complete" >&2
            exit 1
        fi
    elif echo "${sync_result}" | grep -qi "failed"; then
        echo "✗ VMaaS sync service failed to start" >&2
        echo "Error: ${sync_result}" >&2
        exit 1
    else
        echo "✓ VMaaS sync started" >&2
    fi

    # Wait for sync to complete
    echo "Waiting for VMaaS sync (max 10 minutes)..." >&2
    max_wait=600
    elapsed=0

    while (( elapsed < max_wait )); do
        service_status=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "systemctl show -p ActiveState iop-service-vuln-vmaas-sync.service --value 2>/dev/null || echo 'unknown'")

        if [[ "${service_status}" == "inactive" ]]; then
            # Check exit code and result
            status_info=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
                result=\$(systemctl show -p Result iop-service-vuln-vmaas-sync.service --value 2>/dev/null || echo 'unknown')
                exit_code=\$(systemctl show -p ExecMainStatus iop-service-vuln-vmaas-sync.service --value 2>/dev/null || echo '1')
                echo \"RESULT:\${result}:EXIT:\${exit_code}\"
            ")

            result=$(echo "${status_info}" | sed 's/RESULT:\([^:]*\).*/\1/')
            exit_code=$(echo "${status_info}" | sed 's/.*EXIT:\([0-9]*\)/\1/')

            if [[ "${result}" == "success" ]] && [[ "${exit_code}" == "0" ]]; then
                echo "✓ VMaaS sync completed" >&2
                break
            else
                echo "✗ VMaaS sync failed (result: ${result}, exit: ${exit_code})" >&2
                # Show recent logs
                echo "Recent logs:" >&2
                ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "journalctl -u iop-service-vuln-vmaas-sync.service --since '@${sync_start_time}' --no-pager | tail -20" >&2
                exit 1
            fi
        elif [[ "${service_status}" == "failed" ]]; then
            echo "✗ VMaaS sync service failed" >&2
            exit 1
        fi

        sleep 10
        elapsed=$((elapsed + 10))
    done

    if (( elapsed >= max_wait )); then
        echo "✗ VMaaS sync timeout after ${max_wait}s" >&2
        exit 1
    fi
    echo "" >&2

    # Step 4: Verify sync results from logs
    echo "Verifying sync results..." >&2
    sync_results=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
        # Get logs since sync started
        logs=\$(journalctl -u iop-service-vuln-vmaas-sync.service --since '@${sync_start_time}' --no-pager)

        # Extract CVE count: Fetched X CVEs from VMaaS
        cve_count=\$(echo \"\${logs}\" | grep -o 'Fetched [0-9]\\+ CVEs from VMaaS' | tail -1 | grep -o '[0-9]\\+' || echo '0')

        # Extract repository count: Fetched X repos
        repo_count=\$(echo \"\${logs}\" | grep -o 'Fetched [0-9]\\+ repos' | tail -1 | grep -o '[0-9]\\+' || echo '0')

        # Check for completion markers
        has_metadata=\$(echo \"\${logs}\" | grep 'Finished syncing CVE metadata' | wc -l)
        has_finished=\$(echo \"\${logs}\" | grep 'VMaaS sync finished' | wc -l)

        echo \"CVE:\${cve_count}:REPO:\${repo_count}:META:\${has_metadata}:FIN:\${has_finished}\"
    ")

    cve_count=$(echo "${sync_results}" | sed 's/CVE:\([0-9]*\).*/\1/')
    repo_count=$(echo "${sync_results}" | sed 's/.*REPO:\([0-9]*\).*/\1/')
    has_metadata=$(echo "${sync_results}" | sed 's/.*META:\([0-9]*\).*/\1/')
    has_finished=$(echo "${sync_results}" | sed 's/.*FIN:\([0-9]*\)/\1/')

    if [[ "${cve_count}" == "0" ]] || [[ "${has_metadata}" == "0" ]] || [[ "${has_finished}" == "0" ]]; then
        echo "✗ Sync verification failed" >&2
        echo "CVEs: ${cve_count}, Metadata marker: ${has_metadata}, Finished marker: ${has_finished}" >&2
        exit 1
    fi

    echo "✓ Sync results:" >&2
    echo "  - CVEs: ${cve_count}" >&2
    echo "  - Repositories: ${repo_count} (may be 0 for differential sync)" >&2

    if [[ "${cve_count}" -lt 1000 ]]; then
        echo "⚠ Warning: CVE count is low (${cve_count}). Initial sync typically yields >60,000" >&2
    fi

    echo "" >&2
    echo "=== Phase 4 Complete ===" >&2
    echo "Vulnerability data sync completed successfully" >&2
    echo "" >&2
fi  # End of Phase 4 (setup mode only)

echo "" >&2

# Phase 5: Setup Insights Client on managed hosts
echo "=== Phase 5: Setup Insights Client on managed hosts ===" >&2
echo "" >&2

# Process each host in INSIGHTS_INSTALL_HOSTS
for host in ${INSIGHTS_INSTALL_HOSTS}; do
    host_fqdn="${host}.${INSIGHTS_HOST_DOMAIN}"

    echo "--- Processing ${host} (${host_fqdn}) ---" >&2

    # Check if this host should be registered
    should_register=false
    for reg_host in ${INSIGHTS_REGISTER_HOSTS}; do
        if [[ "${host}" == "${reg_host}" ]]; then
            should_register=true
            break
        fi
    done

    # Step 1: Check SSH connectivity and sudo
    echo "Checking SSH connection to ${host}..." >&2
    if ! ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "echo 'SSH OK'" >/dev/null 2>&1; then
        echo "✗ Failed to connect to ${host}" >&2
        exit 1
    fi
    echo "✓ SSH connection OK" >&2

    if ! ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "id -u" | grep -q "^0$"; then
        echo "✗ sudo permission failed on ${host}" >&2
        exit 1
    fi
    echo "✓ sudo permission OK" >&2

    # Step 2: Check and install insights-client
    echo "Checking insights-client on ${host}..." >&2
    if ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "rpm -q insights-client >/dev/null 2>&1"; then
        installed=$(ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "rpm -q insights-client")
        echo "✓ insights-client already installed: ${installed}" >&2
    else
        echo "Installing insights-client on ${host}..." >&2
        ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "yum install -y insights-client" >/dev/null
        echo "✓ insights-client installed" >&2
    fi

    # Step 3: Registration (only for hosts in INSIGHTS_REGISTER_HOSTS)
    if ${should_register}; then
        echo "Configuring registration for ${host}..." >&2

        # Set Satellite host parameter
        ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
            # Set parameter (try with --parameter-type first, fallback without)
            if ! hammer host set-parameter \
                --host ${host_fqdn} \
                --name host_registration_insights \
                --parameter-type boolean \
                --value true 2>/dev/null; then
                hammer host set-parameter \
                    --host ${host_fqdn} \
                    --name host_registration_insights \
                    --value true
            fi
        " >/dev/null
        echo "✓ Satellite host parameter configured" >&2

        # Check registration status
        reg_status=$(ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "insights-client --status 2>&1 | head -3" || echo "unknown")

        if echo "${reg_status}" | grep -q "System is registered"; then
            echo "✓ Already registered to Insights" >&2
        else
            echo "Registering ${host} to Insights via Satellite..." >&2
            ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "insights-client --register" >/dev/null
            echo "✓ Insights registration completed" >&2
        fi

        # Send initial data
        echo "Sending data to Insights from ${host}..." >&2
        ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "insights-client" >/dev/null
        echo "✓ Initial Insights data sent" >&2
    else
        echo "⊘ Registration skipped (not in INSIGHTS_REGISTER_HOSTS)" >&2
    fi

    echo "" >&2
done

# Final Verification
echo "=== Final Verification ===" >&2
echo "" >&2

echo "Checking IoP services..." >&2
iop_containers=$(ssh_exec "${SATELLITE_USER}" "${SATELLITE_HOST}" "
    podman ps --filter 'label=com.redhat.component' --format '{{.Names}}' | { grep iop || true; } | wc -l
")
iop_containers=$(echo "${iop_containers}" | tr -d ' ')
echo "✓ IoP containers running: ${iop_containers}" >&2

echo "" >&2
echo "Checking Insights Client status on managed hosts..." >&2
for host in ${INSIGHTS_INSTALL_HOSTS}; do
    echo "--- ${host} ---" >&2

    # Check if host is in register list
    should_register=false
    for reg_host in ${INSIGHTS_REGISTER_HOSTS}; do
        if [[ "${host}" == "${reg_host}" ]]; then
            should_register=true
            break
        fi
    done

    # Check installation
    if ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "rpm -q insights-client >/dev/null 2>&1"; then
        installed=$(ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "rpm -q insights-client" 2>/dev/null || echo "unknown")
        echo "  Install: ${installed}" >&2
    else
        echo "  Install: Not installed" >&2
    fi

    # Check registration (only for register hosts)
    if ${should_register}; then
        reg_status=$(ssh_exec "${INSIGHTS_SSH_USER}" "${host}" "insights-client --status 2>&1 | grep -E 'System is registered|not registered' | head -1" 2>/dev/null || echo "unknown")
        echo "  Registration: ${reg_status}" >&2
    else
        echo "  Registration: SKIP (not in INSIGHTS_REGISTER_HOSTS)" >&2
    fi

    echo "" >&2
done

if [[ "${MODE}" == "setup" ]]; then
    echo "=== Setup Complete ===" >&2
else
    echo "=== Hosts Setup Complete ===" >&2
fi
echo "" >&2

if [[ "${MODE}" == "setup" ]]; then
    echo "Next steps:" >&2
    echo "1. Wait 5-10 minutes for vulnerability data processing" >&2
    echo "2. Test vulnerability reporting:" >&2
    echo "   python3 satellite_vulnerability.py --top 10" >&2
    echo "" >&2
    echo "Known issues:" >&2
    echo "- PostgreSQL 'stack depth limit exceeded' may occur during reposcan" >&2
    echo "  of RHEL 8 repositories. This does not affect the final sync results." >&2
    echo "- If you see this error, the reposcan will retry and eventually succeed." >&2
    echo "" >&2
fi
