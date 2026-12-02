#!/bin/bash
# Orchestrate the RHDP demo setup from macOS (including Bash 3.2).
set +x
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_ROOT="${SCRIPT_DIR}/.demo-local/rhdp"
unset AAP_URL AAP_TOKEN SATELLITE_URL SATELLITE_USERNAME SATELLITE_PASSWORD \
    SLACK_WEBHOOK_URL WEBHOOK_TOKEN REGISTRY_USERNAME REGISTRY_PASSWORD

usage() {
    cat <<'USAGE'
Usage: ./setup-demo.sh [--domain RHDP_DOMAIN] [--dry-run | --verify | --from 0-7]

Default   Set up a new RHDP environment or resume the selected environment.
--dry-run Print the setup plan.
--verify  Check the selected environment using read-only operations.
--from N  Resume at Phase N after the preceding phases have completed.
--domain  Select an RHDP environment without the domain prompt.
USAGE
}

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

mode=setup
from_phase=
RHDP_DOMAIN=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --domain)
            [[ $# -ge 2 && -z "${RHDP_DOMAIN}" && -n "$2" ]] || fail 'Specify one RHDP domain.'
            RHDP_DOMAIN="$2"
            shift
            ;;
        --from)
            [[ "${mode}" == setup && -z "${from_phase}" && ${2:-} =~ ^[0-7]$ ]] ||
                fail '--from requires one Phase number from 0 to 7 and setup mode.'
            from_phase="$2"
            shift
            ;;
        --dry-run|--verify)
            [[ "${mode}" == setup && -z "${from_phase}" ]] || fail 'Specify one execution mode.'
            mode="${1#--}"
            ;;
        -h|--help) usage; exit 0 ;;
        *) fail "Unknown option: $1" ;;
    esac
    shift
done

PHASE_NAMES=(
    'Prepare Mac and Python virtual environment'
    'Configure Bastion SSH and check SSH and sudo on internal hosts'
    'Set up Lightspeed and Insights Client'
    'Set up the Satellite Content View'
    'Restore and configure AAP resources'
    'Set up and deploy OSS ansible-rulebook'
    'Configure the Satellite Webhook and start the Rulebook'
    'Verify the demo environment'
)
if [[ "${mode}" == dry-run ]]; then
    for phase in {0..7}; do
        printf 'Phase %s  %s\n' "${phase}" "${PHASE_NAMES[${phase}]}"
    done
    exit 0
fi

if [[ -z "${RHDP_DOMAIN}" ]]; then
    read -r -p 'RHDP domain: ' RHDP_DOMAIN
fi
RHDP_DOMAIN="$(printf '%s' "${RHDP_DOMAIN}" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
[[ "${RHDP_DOMAIN}" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] ||
    fail 'Enter the RHDP DNS domain without a scheme or an ansible-1 prefix.'
[[ "${RHDP_DOMAIN}" != ansible-1.* ]] || fail 'Enter the RHDP DNS domain without the ansible-1 prefix.'

STATE_DIR="${STATE_ROOT}/${RHDP_DOMAIN}"
VENV="${STATE_DIR}/venv"
LIGHTSPEED_ENV="${STATE_DIR}/lightspeed.env"
CREDENTIALS_ENV="${STATE_DIR}/credentials.env"
PHASE_FILE="${STATE_DIR}/phase"
BASTION_HOST="ansible-1.${RHDP_DOMAIN}"
SATELLITE_URL="https://satellite.${RHDP_DOMAIN}"
SATELLITE_USERNAME=admin
AAP_URL="https://${BASTION_HOST}"

private_file() {
    local path="$1" permissions
    [[ -f "${path}" && ! -L "${path}" && -O "${path}" ]] || return 1
    permissions=$(stat -f '%Lp' "${path}" 2>/dev/null) ||
        permissions=$(stat -c '%a' "${path}") || return 1
    [[ "${permissions}" == 600 ]]
}

save_assignments() {
    local path="$1" name
    shift
    for name in "$@"; do
        printf '%s=%q\n' "${name}" "${!name}"
    done > "${path}.tmp"
    mv -f "${path}.tmp" "${path}"
}

load_environment() {
    private_file "${LIGHTSPEED_ENV}" && private_file "${CREDENTIALS_ENV}" ||
        fail 'Environment files are absent or do not have owner-only 600 permissions.'
    source "${LIGHTSPEED_ENV}"
    source "${CREDENTIALS_ENV}"
    [[ "${BASTION_HOST}" == "ansible-1.${RHDP_DOMAIN}" ]] || fail 'Saved connection settings do not match the selected domain.'
    [[ -n "${SATELLITE_PASSWORD:-}" && ${AAP_TOKEN:-} =~ ^[A-Za-z0-9._~+/=-]+$ &&
        "${SLACK_WEBHOOK_URL:-}" == https://* && ${WEBHOOK_TOKEN:-} =~ ^[A-Fa-f0-9]{64}$ ]] ||
        fail 'Saved environment credentials are incomplete or invalid.'
}

read_secret() {
    local name="$1" prompt="$2"
    IFS= read -r -s -p "${prompt}: " "${name}"
    printf '\n' >&2
}

bastion_ssh() {
    local tty_options=()
    if [[ "${1:-}" == -T || "${1:-}" == -tt ]]; then
        tty_options=("$1")
        shift
    fi
    ssh ${tty_options[@]+"${tty_options[@]}"} -p "${BASTION_PORT}" -o BatchMode=yes -o ConnectTimeout=10 \
        -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o CheckHostIP=no -o ControlPath=none \
        "${BASTION_USER}@${BASTION_HOST}" "$@"
}

BASTION_PASSWORD=
collect_registry_credentials() {
    local username
    read -r -p 'Red Hat Registry user (leave blank to use saved or preconfigured credentials): ' username
    if [[ -n "${username}" ]]; then
        REGISTRY_USERNAME="${username}"
        read_secret REGISTRY_PASSWORD 'Red Hat Registry password'
        [[ -n "${REGISTRY_PASSWORD}" ]] || fail 'The Red Hat Registry password is required.'
    fi
}

collect_environment() {
    read -r -p 'Bastion SSH user [student]: ' BASTION_USER
    BASTION_USER="${BASTION_USER:-student}"
    [[ "${BASTION_USER}" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || fail 'Invalid Bastion SSH user.'
    read -r -p 'Bastion SSH port [22]: ' BASTION_PORT
    BASTION_PORT="${BASTION_PORT:-22}"
    [[ "${BASTION_PORT}" =~ ^[1-9][0-9]{0,4}$ && "${BASTION_PORT}" -le 65535 ]] ||
        fail 'Invalid Bastion SSH port.'
    IFS= read -r -p "SSH public key [${HOME}/.ssh/id_rsa.pub]: " SSH_KEY_PATH
    SSH_KEY_PATH="${SSH_KEY_PATH:-${HOME}/.ssh/id_rsa.pub}"
    SSH_KEY_PATH="${SSH_KEY_PATH/#\~/$HOME}"
    [[ -f "${SSH_KEY_PATH}" ]] || fail 'The SSH public key file is missing.'
    read_secret SATELLITE_PASSWORD 'Satellite admin password'
    read_secret AAP_TOKEN 'AAP OAuth Token'
    read_secret SLACK_WEBHOOK_URL 'Slack Incoming Webhook URL'
    [[ -n "${SATELLITE_PASSWORD}" && "${AAP_TOKEN}" =~ ^[A-Za-z0-9._~+/=-]+$ &&
        "${SLACK_WEBHOOK_URL}" == https://* ]] || fail 'Check the Satellite, AAP and Slack credentials.'
    REGISTRY_USERNAME=
    REGISTRY_PASSWORD=
    collect_registry_credentials
    WEBHOOK_TOKEN=$(openssl rand -hex 32)
    [[ "${WEBHOOK_TOKEN}" =~ ^[A-Fa-f0-9]{64}$ ]] || fail 'Could not generate an EDA Webhook Token.'

    SATELLITE_USER=ec2-user
    SATELLITE_HOST=satellite
    NODE1_USER=ec2-user
    NODE1_HOST=node1
    NODE1_HOSTNAME=node1.example.com
    INSIGHTS_INSTALL_HOSTS='node1 node2 node3'
    INSIGHTS_REGISTER_HOSTS='node1 node2'
    INSIGHTS_SSH_USER=ec2-user
    INSIGHTS_HOST_DOMAIN=example.com
}

prepare_ssh_auth() {
    if ! bastion_ssh true </dev/null >/dev/null 2>&1; then
        # Let OpenSSH ask for first-use host key confirmation without requesting a password.
        ssh -p "${BASTION_PORT}" -o PreferredAuthentications=none -o ConnectTimeout=10 \
            "${BASTION_USER}@${BASTION_HOST}" true </dev/null || true
        if ! bastion_ssh true </dev/null >/dev/null 2>&1; then
            read_secret BASTION_PASSWORD 'Bastion SSH password'
            [[ -n "${BASTION_PASSWORD}" ]] || fail 'A Bastion SSH password is required to bootstrap access.'
        fi
    fi
}

phase0() {
    local cmd
    for cmd in python3 jq git ssh openssl curl; do
        command -v "${cmd}" >/dev/null || fail "Required command missing: ${cmd}"
    done
    python3 -B -c 'import sys; sys.exit(sys.version_info < (3, 10))' || fail 'Python 3.10 or newer is required.'
    if [[ ! -x "${VENV}/bin/python" ]]; then
        python3 -m venv "${VENV}"
    fi
    "${VENV}/bin/python" -m pip install -r "${SCRIPT_DIR}/requirements.txt" 'ansible-core>=2.16'
}

check_internal_ssh() {
    local user="$1" host="$2" target output strict_command line unknown_key=false
    local options='-T -o ConnectTimeout=10 -o UpdateHostKeys=no -o ControlPath=none -o CheckHostIP=no -o VerifyHostKeyDNS=no'
    local root_check='test "$(id -u)" = 0'
    local unknown_diagnostic='^[[:blank:]]*No [^[:blank:]]+ host key is known for ([^[:blank:]]+) and you have requested strict checking\.[[:blank:]]*$'
    [[ "${user}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ && "${host}" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] ||
        fail 'Invalid internal SSH user or hostname in the saved connection settings.'
    target="${user}@${host}"
    strict_command="LC_ALL=C ssh ${options} -o BatchMode=yes -o StrictHostKeyChecking=yes ${target} 'sudo -n bash -s'"

    printf 'Checking SSH and passwordless sudo from the Bastion to %s\n' "${target}" >&2
    # Bash 3.2 can run the inherited ERR trap inside a conditional command substitution.
    if output=$(trap - ERR; bastion_ssh -T "${strict_command}" <<< "${root_check}" 2>&1); then
        return 0
    fi
    # Strip terminal escape sequences, CR and other control bytes, preserving lines and tabs.
    output=$(LC_ALL=C sed -E $'s/\033\\[[0-?]*[ -/]*[@-~]//g' <<< "${output}" |
        LC_ALL=C tr -d '\000-\010\013-\037\177')
    printf '%s\n' "${output}" >&2
    while IFS= read -r line; do
        case "${line}" in
            *'REMOTE HOST IDENTIFICATION HAS CHANGED!'*|*"Host key for ${host} has changed"*|*'REVOKED HOST KEY DETECTED'*)
                fail "SSH host key mismatch or revocation on ${host}. Verify the key with a trusted source."
                ;;
        esac
        if [[ "${line}" =~ ${unknown_diagnostic} && "${BASH_REMATCH[1]}" == "${host}" ]]; then
            unknown_key=true
        fi
    done <<< "${output}"
    "${unknown_key}" || fail "SSH or passwordless sudo failed on ${host}. Check the preceding diagnostic."

    [[ -t 0 ]] || fail "Verify the host key for ${host} in an interactive terminal and rerun Phase 1."
    printf 'Compare the host key fingerprint for %s with a trusted source before confirming.\n' "${host}" >&2
    # OpenSSH on the Bastion reads its confirmation from the allocated terminal.
    bastion_ssh -tt "LC_ALL=C ssh ${options} -o BatchMode=no -o StrictHostKeyChecking=ask \
        -o PreferredAuthentications=publickey -o NumberOfPasswordPrompts=0 ${target} true" ||
        fail "Initial SSH connection to ${host} failed."
    bastion_ssh -T "${strict_command}" <<< "${root_check}" ||
        fail "SSH or passwordless sudo failed on ${host} after host key confirmation."
}

phase1() {
    local host hosts
    DEMO_SSH_PASSWORD="${BASTION_PASSWORD}" "${SCRIPT_DIR}/bootstrap-ssh.sh" \
        -i "${SSH_KEY_PATH}" -p "${BASTION_PORT}" "${BASTION_USER}@${BASTION_HOST}"
    BASTION_PASSWORD=
    bastion_ssh true </dev/null
    check_internal_ssh "${SATELLITE_USER}" "${SATELLITE_HOST}"
    IFS=' ' read -r -a hosts <<< "${INSIGHTS_INSTALL_HOSTS}"
    for host in "${hosts[@]}"; do
        check_internal_ssh "${INSIGHTS_SSH_USER}" "${host}"
    done
}

phase2() {
    local cv
    cv=$("${SCRIPT_DIR}/setup-patch-demo.sh" "${LIGHTSPEED_ENV}" probe)
    case "${cv}" in
        present) "${SCRIPT_DIR}/setup-lightspeed-simple.sh" "${LIGHTSPEED_ENV}" verify ;;
        absent)
            "${SCRIPT_DIR}/setup-lightspeed-simple.sh" "${LIGHTSPEED_ENV}" precheck
            REGISTRY_USERNAME="${REGISTRY_USERNAME}" REGISTRY_PASSWORD="${REGISTRY_PASSWORD}" \
                LIGHTSPEED_NONINTERACTIVE=1 "${SCRIPT_DIR}/setup-lightspeed-simple.sh" "${LIGHTSPEED_ENV}" setup
            "${SCRIPT_DIR}/setup-lightspeed-simple.sh" "${LIGHTSPEED_ENV}" verify
            ;;
        *) fail 'Could not determine whether the demo Content View exists.' ;;
    esac
}

phase3() {
    local cv
    cv=$("${SCRIPT_DIR}/setup-patch-demo.sh" "${LIGHTSPEED_ENV}" probe)
    case "${cv}" in
        present) "${SCRIPT_DIR}/setup-patch-demo.sh" "${LIGHTSPEED_ENV}" verify ;;
        absent) "${SCRIPT_DIR}/setup-patch-demo.sh" "${LIGHTSPEED_ENV}" setup ;;
        *) fail 'Could not determine whether the demo Content View exists.' ;;
    esac
    satellite_setup --verify-baseline
}

satellite_setup() (
    export SATELLITE_URL SATELLITE_USERNAME SATELLITE_PASSWORD WEBHOOK_TOKEN
    export SATELLITE_SSH_HOST="${SATELLITE_HOST}"
    "${VENV}/bin/python" -B "${SCRIPT_DIR}/setup-satellite-webhook.py" "${LIGHTSPEED_ENV}" "$@"
)

phase4() (
    local satellite_ids satellite_ip script
    export PATH="${VENV}/bin:${PATH}"
    export AAP_URL AAP_TOKEN
    "${SCRIPT_DIR}/restore-demo.sh" --non-interactive

    satellite_ids=$(satellite_setup --lookup)
    read -r SATELLITE_ORGANIZATION_ID SATELLITE_LOCATION_ID <<< "${satellite_ids}"
    [[ "${SATELLITE_ORGANIZATION_ID}" =~ ^[1-9][0-9]*$ && "${SATELLITE_LOCATION_ID}" =~ ^[1-9][0-9]*$ ]] ||
        fail 'Could not resolve the Satellite organization and location.'

    satellite_ip=$(bastion_ssh "getent ahostsv4 satellite | awk 'NR==1 {print \$1}'" </dev/null)
    [[ "${satellite_ip}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || fail 'Could not resolve the internal Satellite IP.'
    SATELLITE_SSH_HOST="${satellite_ip}" SATELLITE_SSH_USER="${SATELLITE_USER}" \
        SATELLITE_URL="${SATELLITE_URL}" SATELLITE_USERNAME="${SATELLITE_USERNAME}" SATELLITE_PASSWORD="${SATELLITE_PASSWORD}" \
        SATELLITE_ORGANIZATION_ID="${SATELLITE_ORGANIZATION_ID}" SATELLITE_LOCATION_ID="${SATELLITE_LOCATION_ID}" \
        SLACK_WEBHOOK_URL="${SLACK_WEBHOOK_URL}" "${VENV}/bin/python" -B "${SCRIPT_DIR}/setup-vulnerability-report.py"
    for script in setup-eda-patch-workflow.py setup-content-view-promote.py setup-patch-demo-reset.py; do
        "${VENV}/bin/python" -B "${SCRIPT_DIR}/${script}"
    done
)

eda_credentials() {
    printf 'AAP_URL=%q\nAAP_TOKEN=%q\nWEBHOOK_TOKEN=%q\n' "${AAP_URL}" "${AAP_TOKEN}" "${WEBHOOK_TOKEN}"
}

check_eda_credentials() {
    eda_credentials | bastion_ssh 'file="$HOME/eda-demo/credentials.env"
        test -f "$file" && test ! -L "$file" && test -O "$file" &&
        test "$(stat -c %a "$file")" = 600 && cmp -s "$file" -'
}

save_eda_credentials() {
    local install_credentials
    install_credentials=$(cat <<'REMOTE'
set -eu
umask 077
cd "$HOME/eda-demo"
temp_file=$(mktemp .credentials.XXXXXX)
trap 'rm -f "$temp_file"' EXIT
cat > "$temp_file"
mv -fT "$temp_file" credentials.env
REMOTE
)
    eda_credentials | bastion_ssh "${install_credentials}"
}

manage_rulebook() {
    bastion_ssh "\"\$HOME/eda-demo/manage-rulebook.sh\" $1" </dev/null
}

phase5() (
    if check_eda_credentials && manage_rulebook check >/dev/null 2>&1; then
        printf 'Reusing the running Rulebook for this environment.\n'
        return
    fi
    export DRY_RUN=false
    "${SCRIPT_DIR}/setup-eda-rulebook.sh" "${LIGHTSPEED_ENV}" precheck
    "${SCRIPT_DIR}/setup-eda-rulebook.sh" "${LIGHTSPEED_ENV}" setup
    SATELLITE_URL="${SATELLITE_URL}" SATELLITE_USERNAME="${SATELLITE_USERNAME}" SATELLITE_PASSWORD="${SATELLITE_PASSWORD}" \
        SATELLITE_SSH_HOST="${SATELLITE_HOST}" EDA_SETUP_MANAGED=1 \
        "${SCRIPT_DIR}/setup-eda-rulebook.sh" "${LIGHTSPEED_ENV}" deploy
    save_eda_credentials
    check_eda_credentials || fail 'Could not verify the managed EDA credentials on the Bastion.'
)

phase6() {
    check_eda_credentials || fail 'Re-run Phase 5 to configure the EDA credentials on the Bastion.'
    satellite_setup
    manage_rulebook start
    manage_rulebook check
}

phase7() {
    bastion_ssh true </dev/null
    "${SCRIPT_DIR}/setup-lightspeed-simple.sh" "${LIGHTSPEED_ENV}" verify
    "${SCRIPT_DIR}/setup-patch-demo.sh" "${LIGHTSPEED_ENV}" verify
    satellite_setup --verify-baseline
    AAP_URL="${AAP_URL}" AAP_TOKEN="${AAP_TOKEN}" PATH="${VENV}/bin:${PATH}" \
        "${SCRIPT_DIR}/restore-demo.sh" --verify-demo
    satellite_setup --verify
    check_eda_credentials || fail 'The EDA credentials on the Bastion are missing, insecure or differ from the saved values.'
    manage_rulebook check
}

record_phase() {
    printf '%s\n' "$1" > "${PHASE_FILE}.tmp"
    mv -f "${PHASE_FILE}.tmp" "${PHASE_FILE}"
}

run_phase() {
    phase="$1"
    printf '\nPhase %s  %s\n' "${phase}" "${PHASE_NAMES[${phase}]}" >&2
    "phase${phase}"
}

if [[ "${mode}" == verify ]]; then
    load_environment
    run_phase 7
    printf 'Verification completed.\n'
    exit 0
fi

mkdir -p "${STATE_DIR}"
mkdir "${STATE_DIR}/lock" 2>/dev/null || fail 'This environment is locked by another setup.'
trap 'rmdir "${STATE_DIR}/lock"' EXIT
last=-1
phase=
trap 'printf "Setup failed%s. Check the preceding error and rerun for the same RHDP domain.\n" "${phase:+ in Phase ${phase}}" >&2' ERR
set -E

if [[ -f "${PHASE_FILE}" ]]; then
    read -r last < "${PHASE_FILE}"
    [[ "${last}" =~ ^[0-7]$ ]] || fail 'Invalid saved Phase progress.'
fi
start="${from_phase:-$((last + 1))}"
(( start <= last + 1 )) || fail 'Complete the earlier phases for this RHDP environment first.'
if [[ -e "${CREDENTIALS_ENV}" || -L "${CREDENTIALS_ENV}" ]]; then
    load_environment
    if (( start <= 2 )); then
        collect_registry_credentials
        save_assignments "${CREDENTIALS_ENV}" SATELLITE_PASSWORD AAP_TOKEN SLACK_WEBHOOK_URL \
            WEBHOOK_TOKEN REGISTRY_USERNAME REGISTRY_PASSWORD
    fi
else
    (( last == -1 )) || fail 'Saved environment files are required to resume.'
    collect_environment
    save_assignments "${LIGHTSPEED_ENV}" BASTION_USER BASTION_HOST BASTION_PORT SSH_KEY_PATH \
        SATELLITE_USER SATELLITE_HOST NODE1_USER NODE1_HOST NODE1_HOSTNAME \
        INSIGHTS_INSTALL_HOSTS INSIGHTS_REGISTER_HOSTS INSIGHTS_SSH_USER INSIGHTS_HOST_DOMAIN
    save_assignments "${CREDENTIALS_ENV}" SATELLITE_PASSWORD AAP_TOKEN SLACK_WEBHOOK_URL \
        WEBHOOK_TOKEN REGISTRY_USERNAME REGISTRY_PASSWORD
fi

if (( start <= 1 )); then
    prepare_ssh_auth
fi
if (( start <= last )); then
    # An explicit restart invalidates the previous results from this phase onward.
    if (( start == 0 )); then
        rm -f "${PHASE_FILE}"
    else
        record_phase "$((start - 1))"
    fi
fi

if (( start == 8 )); then
    run_phase 7
else
    for ((number = start; number <= 7; number++)); do
        run_phase "${number}"
        record_phase "${number}"
    done
fi
printf '\nDemo environment ready. Launch the demos from the AAP GUI.\n'
