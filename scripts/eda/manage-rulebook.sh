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

        # Check if process exists
        if ! ps -p "${pid}" >/dev/null 2>&1; then
            # Stale PID file
            rm -f "${EDA_PIDFILE}"
            return 1
        fi

        # Verify it's our ansible-rulebook process
        # Check command line for rulebook file
        if ps -p "${pid}" -o args= | grep -q "satellite-promote"; then
            return 0
        else
            # PID reused by different process
            rm -f "${EDA_PIDFILE}"
            return 1
        fi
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
    local port="$1"
    if ss -tln 2>/dev/null | grep -q ":${port}\s"; then
        return 0
    elif netstat -tln 2>/dev/null | grep -q ":${port}\s"; then
        return 0
    else
        return 1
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

    # Check if port is already in use
    if is_port_in_use "${EDA_PORT}"; then
        echo "Error: Port ${EDA_PORT} is already in use" >&2
        echo "Check for other processes: ss -tlnp | grep ${EDA_PORT}" >&2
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
        --verbose \
        > "${EDA_LOGFILE}" 2>&1 &

    local pid=$!
    echo "${pid}" > "${EDA_PIDFILE}"

    # Set restrictive permissions on log file
    chmod 600 "${EDA_LOGFILE}"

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
            if [[ -f "${EDA_LOGFILE}" ]]; then
                echo "" >&2
                echo "Last 20 lines of log:" >&2
                tail -20 "${EDA_LOGFILE}" >&2
            fi
            exit 1
        fi

        # Check if port is listening
        if is_port_in_use "${EDA_PORT}"; then
            # Verify it's our process listening
            if command -v lsof >/dev/null 2>&1; then
                if lsof -i ":${EDA_PORT}" -sTCP:LISTEN 2>/dev/null | grep -q "${pid}"; then
                    started=true
                    break
                fi
            else
                # lsof not available, assume it's our process
                started=true
                break
            fi
        fi
    done

    if ! ${started}; then
        echo "Warning: Webhook port ${EDA_PORT} not listening after ${max_wait} seconds" >&2
        echo "Process is running but may still be initializing" >&2
        echo "Check status with: $(basename "$0") status" >&2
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

        # Check port
        if is_port_in_use "${EDA_PORT}"; then
            echo "Webhook: Listening on port ${EDA_PORT} ✓"

            # Show which process owns the port
            if command -v lsof >/dev/null 2>&1; then
                local port_owner
                port_owner=$(lsof -i ":${EDA_PORT}" -sTCP:LISTEN 2>/dev/null | tail -1 | awk '{print $2}' || echo "")
                if [[ -n "${port_owner}" ]] && [[ "${port_owner}" != "${pid}" ]]; then
                    echo "  ⚠ Warning: Port ${EDA_PORT} is owned by PID ${port_owner}, not ${pid}"
                fi
            fi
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
