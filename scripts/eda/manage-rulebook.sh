#!/bin/bash
# ansible-rulebook Management Script
# Manages ansible-rulebook process on ansible-1

set -euo pipefail

# EDA environment settings
EDA_DIR="${HOME}/eda-demo"
EDA_VENV="${EDA_DIR}/venv"
EDA_COLLECTIONS="${EDA_DIR}/collections"
EDA_RULEBOOK="${EDA_DIR}/satellite-promote.yml"
EDA_LOGFILE="${EDA_DIR}/ansible-rulebook.log"
EDA_PIDFILE="${EDA_DIR}/ansible-rulebook.pid"
EDA_PORT="5000"

# Detect JAVA_HOME
if [[ -z "${JAVA_HOME:-}" ]]; then
    if [[ -x /usr/bin/java ]]; then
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
  logs        Show ansible-rulebook logs (tail -f)

Environment Variables (required for start):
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

EOF
    exit 0
}

# Check if ansible-rulebook process is running
is_running() {
    if [[ -f "${EDA_PIDFILE}" ]]; then
        local pid
        pid=$(cat "${EDA_PIDFILE}")
        if ps -p "${pid}" >/dev/null 2>&1; then
            # Verify it's actually ansible-rulebook
            if ps -p "${pid}" -o comm= | grep -q "ansible-rulebook"; then
                return 0
            fi
        fi
        # Stale PID file
        rm -f "${EDA_PIDFILE}"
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

# Start ansible-rulebook
start_rulebook() {
    echo "Starting ansible-rulebook..."

    # Check if already running
    if is_running; then
        echo "Error: ansible-rulebook is already running (PID: $(get_pid))" >&2
        exit 1
    fi

    # Validate environment variables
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

    # Set environment variables for ansible-rulebook
    export ANSIBLE_COLLECTIONS_PATH="${EDA_COLLECTIONS}"
    export JAVA_HOME="${JAVA_HOME:-}"

    # Start ansible-rulebook in background
    echo "Starting ansible-rulebook (background)..."
    echo "  Rulebook: ${EDA_RULEBOOK}"
    echo "  AAP URL: ${AAP_URL}"
    echo "  Webhook Port: ${EDA_PORT}"
    echo "  Log file: ${EDA_LOGFILE}"

    nohup "${EDA_VENV}/bin/ansible-rulebook" \
        --rulebook "${EDA_RULEBOOK}" \
        -i localhost, \
        --env-vars webhook_token \
        --controller-url "${AAP_URL}" \
        --controller-token "${AAP_TOKEN}" \
        --controller-ssl-verify no \
        --verbose \
        > "${EDA_LOGFILE}" 2>&1 &

    local pid=$!
    echo "${pid}" > "${EDA_PIDFILE}"

    # Wait a moment for startup
    sleep 3

    # Verify process is still running
    if ! is_running; then
        echo "Error: ansible-rulebook failed to start" >&2
        echo "Check log file: ${EDA_LOGFILE}" >&2
        exit 1
    fi

    echo "✓ ansible-rulebook started (PID: ${pid})"

    # Check if port is listening
    sleep 2
    if ss -tln | grep -q ":${EDA_PORT}"; then
        echo "✓ Webhook listening on port ${EDA_PORT}"
    else
        echo "⚠ Warning: Port ${EDA_PORT} not listening yet (may take a few seconds)"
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
    while ps -p "${pid}" >/dev/null 2>&1 && [[ ${count} -lt 10 ]]; do
        sleep 1
        ((count++))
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

        # Check port
        if ss -tln | grep -q ":${EDA_PORT}"; then
            echo "Webhook: Listening on port ${EDA_PORT}"
        else
            echo "Webhook: NOT listening on port ${EDA_PORT}"
        fi
    else
        echo "Status: NOT RUNNING"
    fi

    echo ""
    echo "Files:"
    echo "  Rulebook: ${EDA_RULEBOOK} $(test -f "${EDA_RULEBOOK}" && echo "(exists)" || echo "(missing)")"
    echo "  Log file: ${EDA_LOGFILE} $(test -f "${EDA_LOGFILE}" && echo "(exists)" || echo "(missing)")"
    echo "  PID file: ${EDA_PIDFILE} $(test -f "${EDA_PIDFILE}" && echo "(exists)" || echo "(not running)")"

    if [[ -f "${EDA_LOGFILE}" ]]; then
        echo ""
        echo "Recent log entries (last 10 lines):"
        tail -n 10 "${EDA_LOGFILE}" 2>/dev/null || echo "  (unable to read log file)"
    fi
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
    logs)
        show_logs
        ;;
    *)
        echo "Error: Unknown command: ${COMMAND}" >&2
        echo "Run '$(basename "$0") --help' for usage" >&2
        exit 1
        ;;
esac
