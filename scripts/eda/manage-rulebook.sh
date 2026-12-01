#!/bin/bash
# ansible-rulebook Management Script
# Manages ansible-rulebook process on ansible-1

set +x
set -euo pipefail
umask 077

# EDA environment settings
EDA_DIR="${HOME}/eda-demo"
EDA_VENV="${EDA_DIR}/venv"
EDA_COLLECTIONS="${EDA_DIR}/collections"
EDA_RULEBOOK="${EDA_DIR}/satellite-promote.yml"
EDA_LOGFILE="${EDA_DIR}/ansible-rulebook.log"
EDA_PIDFILE="${EDA_DIR}/ansible-rulebook.pid"
EDA_CREDENTIALS="${EDA_DIR}/credentials.env"
EDA_PORT="5000"

# Detect JAVA_HOME for Java 17
if [[ -z "${JAVA_HOME:-}" ]]; then
    # Find Java 17 installation
    for java_base in /usr/lib/jvm/java-17-openjdk* /usr/lib/jvm/jre-17-openjdk*; do
        if [[ -d "${java_base}" ]]; then
            JAVA_HOME="${java_base}"
            export JAVA_HOME
            break
        fi
    done

    # Fallback to default java
    if [[ -z "${JAVA_HOME:-}" ]] && [[ -x /usr/bin/java ]]; then
        JAVA_HOME="$(dirname $(dirname $(readlink -f $(which java))))"
        export JAVA_HOME
    fi
fi

# Show usage
show_usage() {
    cat <<EOF
Usage: $(basename "$0") <COMMAND>

Manage ansible-rulebook process for EDA.

Commands:
  start       Start ansible-rulebook (nohup, background)
  stop        Stop ansible-rulebook
  restart     Restart ansible-rulebook
  status      Show ansible-rulebook status
  check       Require the Rulebook process to own its listening port
  logs        Show ansible-rulebook logs (tail -f)

Credentials are loaded from ~/eda-demo/credentials.env when present.
For a manual deployment, set the following environment variables:
  AAP_URL          AAP Controller URL (e.g., https://ansible-1.example.com)
  AAP_TOKEN        AAP OAuth access token
  WEBHOOK_TOKEN    Webhook Bearer token for authentication

Examples:
  # Set environment variables
  export AAP_URL='https://ansible-1.j4f9r.sandbox1359.opentlc.com'
  export AAP_TOKEN='your-aap-oauth-token'
  export WEBHOOK_TOKEN='your-webhook-secret-token'

  # Start rulebook
  $(basename "$0") start

  # Check status
  $(basename "$0") status

  # View logs
  $(basename "$0") logs

  # Stop rulebook
  $(basename "$0") stop

Notes:
  - ansible-rulebook uses EDA_CONTROLLER_TOKEN environment variable for AAP authentication
  - WEBHOOK_TOKEN is converted to webhook_token for use in rulebook

EOF
    exit 0
}

# Check if ansible-rulebook process is running
# Returns 0 if running, 1 if not
is_running() {
    if [[ -f "${EDA_PIDFILE}" ]]; then
        local pid
        pid=$(cat "${EDA_PIDFILE}")

        [[ "${pid}" =~ ^[1-9][0-9]*$ ]] &&
            ps -p "${pid}" -o args= | grep -F "ansible-rulebook" | grep -F -- "${EDA_RULEBOOK}" >/dev/null
        return $?
    fi
    return 1
}

# Get PID if running
get_pid() {
    if [[ -f "${EDA_PIDFILE}" ]]; then
        cat "${EDA_PIDFILE}"
    else
        echo ""
    fi
}

# Check if port is in use
is_port_in_use() {
    local listeners
    listeners=$(ss -H -ltn "sport = :$1") || return 1
    [[ -n "${listeners}" ]]
}

owns_listening_port() {
    local pid="$1" listeners
    listeners=$(ss -H -ltnp "sport = :${EDA_PORT}") || return 1
    [[ "${listeners}" == *"pid=${pid},"* ]]
}

check_rulebook() {
    if ! is_running || ! owns_listening_port "$(get_pid)"; then
        echo "Error: ansible-rulebook is not listening on port ${EDA_PORT}" >&2
        return 1
    fi
    echo "ansible-rulebook is listening on port ${EDA_PORT}"
}

# Start ansible-rulebook
start_rulebook() {
    echo "Starting ansible-rulebook..."

    if is_running; then
        check_rulebook
        return
    fi

    # Check if port is already in use
    if is_port_in_use "${EDA_PORT}"; then
        echo "Error: Port ${EDA_PORT} is already in use" >&2
        echo "Check for other processes: ss -tlnp | grep ${EDA_PORT}" >&2
        exit 1
    fi

    # Validate environment variables
    if [[ -e "${EDA_CREDENTIALS}" || -L "${EDA_CREDENTIALS}" ]]; then
        if [[ ! -f "${EDA_CREDENTIALS}" || -L "${EDA_CREDENTIALS}" || ! -O "${EDA_CREDENTIALS}" ||
            "$(stat -c '%a' "${EDA_CREDENTIALS}")" != 600 ]]; then
            echo "Error: EDA credentials file must have owner-only 600 permissions" >&2
            exit 1
        fi
        source "${EDA_CREDENTIALS}"
    fi
    if [[ -z "${AAP_URL:-}" ]]; then
        echo "Error: AAP_URL environment variable not set" >&2
        echo "Example: export AAP_URL='https://ansible-1.example.com'" >&2
        exit 1
    fi

    if [[ -z "${AAP_TOKEN:-}" ]]; then
        echo "Error: AAP_TOKEN environment variable not set" >&2
        echo "Example: export AAP_TOKEN='your-aap-oauth-token'" >&2
        exit 1
    fi

    if [[ -z "${WEBHOOK_TOKEN:-}" ]]; then
        echo "Error: WEBHOOK_TOKEN environment variable not set" >&2
        echo "Example: export WEBHOOK_TOKEN='your-webhook-secret-token'" >&2
        exit 1
    fi

    # Validate files
    if [[ ! -f "${EDA_RULEBOOK}" ]]; then
        echo "Error: Rulebook not found: ${EDA_RULEBOOK}" >&2
        exit 1
    fi

    if [[ ! -d "${EDA_VENV}" ]]; then
        echo "Error: Virtual environment not found: ${EDA_VENV}" >&2
        echo "Run setup-eda-rulebook.sh first" >&2
        exit 1
    fi
    if [[ -L "${EDA_LOGFILE}" || -L "${EDA_PIDFILE}" ]]; then
        echo "Error: EDA log and PID paths must be regular files" >&2
        exit 1
    fi
    touch "${EDA_LOGFILE}"
    chmod 600 "${EDA_LOGFILE}"

    # Set environment variables for ansible-rulebook
    export ANSIBLE_COLLECTIONS_PATH="${EDA_COLLECTIONS}"
    export JAVA_HOME="${JAVA_HOME:-}"

    # Convert WEBHOOK_TOKEN to webhook_token for rulebook variable
    export webhook_token="${WEBHOOK_TOKEN}"

    # Use EDA_CONTROLLER_TOKEN environment variable for AAP authentication
    # This avoids exposing token in command line arguments
    export EDA_CONTROLLER_TOKEN="${AAP_TOKEN}"

    # Start ansible-rulebook in background
    echo "Starting ansible-rulebook (background)..."
    echo "  Rulebook: ${EDA_RULEBOOK}"
    echo "  AAP URL: ${AAP_URL}"
    echo "  Webhook Port: ${EDA_PORT}"
    echo "  Log file: ${EDA_LOGFILE}"
    echo "  JAVA_HOME: ${JAVA_HOME}"

    nohup "${EDA_VENV}/bin/ansible-rulebook" \
        --rulebook "${EDA_RULEBOOK}" \
        -i localhost, \
        --env-vars webhook_token \
        --controller-url "${AAP_URL}" \
        --controller-ssl-verify no \
        </dev/null > "${EDA_LOGFILE}" 2>&1 &

    local pid=$!
    echo "${pid}" > "${EDA_PIDFILE}"

    # Wait for startup and verify
    echo "Waiting for ansible-rulebook to start..."
    local max_wait=30
    local count=0
    local started=false

    while [[ ${count} -lt ${max_wait} ]]; do
        sleep 1
        count=$((count + 1))

        # Check if process is still running
        if ! is_running; then
            echo "Error: ansible-rulebook failed to start" >&2
            echo "Check log file: ${EDA_LOGFILE}" >&2
            exit 1
        fi

        if owns_listening_port "${pid}"; then
            started=true
            break
        fi
    done

    if ! ${started}; then
        echo "Error: Webhook port ${EDA_PORT} not listening after ${max_wait} seconds" >&2
        exit 1
    else
        echo "✓ ansible-rulebook started successfully (PID: ${pid})"
        echo "✓ Webhook listening on port ${EDA_PORT}"
    fi

    echo ""
    echo "To view logs: $(basename "$0") logs"
    echo "To check status: $(basename "$0") status"
}

# Stop ansible-rulebook
stop_rulebook() {
    echo "Stopping ansible-rulebook..."

    if ! is_running; then
        echo "ansible-rulebook is not running"
        # Clean up stale PID file
        rm -f "${EDA_PIDFILE}"
        return 0
    fi

    local pid
    pid=$(get_pid)

    # Send TERM signal
    echo "Sending SIGTERM to PID ${pid}..."
    kill "${pid}" 2>/dev/null || true

    # Wait for process to stop (max 10 seconds)
    local count=0
    local max_wait=10
    while ps -p "${pid}" >/dev/null 2>&1 && [[ ${count} -lt ${max_wait} ]]; do
        sleep 1
        count=$((count + 1))
    done

    # Force kill if still running
    if ps -p "${pid}" >/dev/null 2>&1; then
        echo "Process did not stop gracefully, sending SIGKILL..."
        kill -9 "${pid}" 2>/dev/null || true
        sleep 1
    fi

    # Verify stopped
    if ps -p "${pid}" >/dev/null 2>&1; then
        echo "Error: Failed to stop ansible-rulebook (PID: ${pid})" >&2
        exit 1
    fi

    # Clean up PID file
    rm -f "${EDA_PIDFILE}"

    echo "✓ ansible-rulebook stopped"
}

# Show status
show_status() {
    echo "=== ansible-rulebook Status ==="
    echo ""

    if is_running; then
        local pid
        pid=$(get_pid)
        echo "Status: RUNNING"
        echo "PID: ${pid}"
        echo "Uptime: $(ps -p "${pid}" -o etime= | xargs)"
        echo ""

        if owns_listening_port "${pid}"; then
            echo "Webhook: Listening on port ${EDA_PORT} ✓"
        else
            echo "Webhook: NOT listening on port ${EDA_PORT} ✗"
        fi
    else
        echo "Status: NOT RUNNING"
    fi

    echo ""
    echo "Files:"
    echo "  Rulebook: ${EDA_RULEBOOK} $(test -f "${EDA_RULEBOOK}" && echo "✓" || echo "✗")"
    echo "  Log file: ${EDA_LOGFILE} $(test -f "${EDA_LOGFILE}" && echo "✓" || echo "✗")"
    echo "  PID file: ${EDA_PIDFILE} $(test -f "${EDA_PIDFILE}" && echo "✓" || echo "✗")"

    echo ""
    echo "Environment:"
    echo "  JAVA_HOME: ${JAVA_HOME:-not set}"
    echo "  ANSIBLE_COLLECTIONS_PATH: ${ANSIBLE_COLLECTIONS_PATH:-not set}"

}

# Show logs
show_logs() {
    if [[ ! -f "${EDA_LOGFILE}" ]]; then
        echo "Error: Log file not found: ${EDA_LOGFILE}" >&2
        exit 1
    fi

    echo "=== ansible-rulebook Logs ==="
    echo "File: ${EDA_LOGFILE}"
    echo "Press Ctrl+C to stop"
    echo ""
    tail -f "${EDA_LOGFILE}"
}

# Main
COMMAND="${1:-}"

if [[ -z "${COMMAND}" ]] || [[ "${COMMAND}" == "-h" ]] || [[ "${COMMAND}" == "--help" ]]; then
    show_usage
fi

case "${COMMAND}" in
    start)
        start_rulebook
        ;;
    stop)
        stop_rulebook
        ;;
    restart)
        stop_rulebook
        sleep 2
        start_rulebook
        ;;
    status)
        show_status
        ;;
    check)
        check_rulebook
        ;;
    logs)
        show_logs
        ;;
    *)
        echo "Error: Unknown command: ${COMMAND}" >&2
        echo "Run '$(basename "$0") --help' for usage" >&2
        exit 1
        ;;
esac
