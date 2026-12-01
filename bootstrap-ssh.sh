#!/bin/bash
# Bootstrap SSH access to RHDP environment
# This script adds your SSH public key to a remote host's authorized_keys
# even when authorized_keys is set to mode 400 (read-only)

set +x
set -euo pipefail

# OpenSSH invokes this entry point only for the password collected by setup-demo.sh.
if [[ "${DEMO_SSH_ASKPASS:-}" == 1 ]]; then
    [[ "${1:-}" == *[Pp]assword:* ]] || exit 1
    printf '%s\n' "${DEMO_SSH_PASSWORD}"
    exit 0
fi

# Usage
show_usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS] USER@HOST

Bootstrap SSH public key access to RHDP environment.

This script:
1. Adds your SSH public key to remote ~/.ssh/authorized_keys
2. Handles RHDP's authorized_keys with mode 400
3. Preserves existing keys and prevents duplicates
4. Verifies passwordless access

REQUIRED:
  USER@HOST          Remote host (e.g., ec2-user@bastion.example.com)

OPTIONS:
  -i, --identity FILE    SSH public key file (default: ~/.ssh/id_rsa.pub)
  -p, --port PORT        SSH port (default: 22)
  -h, --help             Show this help message

EXAMPLES:
  # Bootstrap with default public key
  ./bootstrap-ssh.sh ec2-user@bastion.example.com

  # Use specific public key file
  ./bootstrap-ssh.sh -i ~/.ssh/id_ed25519.pub ec2-user@bastion.example.com

NOTES:
  - You will be prompted for the password once
  - Your password is NOT saved or logged
  - SSH host key verification is NOT disabled
  - Existing authorized_keys are preserved
  - Duplicate keys are automatically prevented

EOF
}

# Parse arguments
IDENTITY_FILE="${HOME}/.ssh/id_rsa.pub"
SSH_PORT="22"
REMOTE_USER_HOST=""

while [[ $# -gt 0 ]]; do
    case $1 in
        -i|--identity)
            IDENTITY_FILE="$2"
            shift 2
            ;;
        -p|--port)
            SSH_PORT="$2"
            shift 2
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        -*)
            echo "Error: Unknown option: $1" >&2
            show_usage >&2
            exit 1
            ;;
        *)
            if [[ -z "${REMOTE_USER_HOST}" ]]; then
                REMOTE_USER_HOST="$1"
            else
                echo "Error: Multiple hosts specified" >&2
                show_usage >&2
                exit 1
            fi
            shift
            ;;
    esac
done

# Validate arguments
if [[ -z "${REMOTE_USER_HOST}" ]]; then
    echo "Error: Remote host not specified" >&2
    show_usage >&2
    exit 1
fi

if [[ ! -f "${IDENTITY_FILE}" ]]; then
    echo "Error: Public key file not found: ${IDENTITY_FILE}" >&2
    exit 1
fi

# Extract user and host
if [[ ! "${REMOTE_USER_HOST}" =~ ^[^@]+@[^@]+$ ]]; then
    echo "Error: Invalid format. Use USER@HOST" >&2
    exit 1
fi

REMOTE_USER="${REMOTE_USER_HOST%@*}"
REMOTE_HOST="${REMOTE_USER_HOST#*@}"

# Read public key
PUBLIC_KEY=$(cat "${IDENTITY_FILE}")

echo "=== Bootstrap SSH Access ==="
echo "Remote: ${REMOTE_USER}@${REMOTE_HOST}:${SSH_PORT}"
echo "Public key: ${IDENTITY_FILE}"
echo ""

# Check if passwordless access already works
echo "Checking current SSH access..."
if ssh -o BatchMode=yes -o ConnectTimeout=5 -p "${SSH_PORT}" "${REMOTE_USER_HOST}" "exit 0" 2>/dev/null; then
    echo "✓ Passwordless SSH access already configured"
    exit 0
fi

echo "Password required. Proceeding with bootstrap..."
echo ""

# Escape public key for safe shell embedding
# This handles special characters, newlines, and trailing whitespace
ESCAPED_PUBLIC_KEY=$(printf '%q' "${PUBLIC_KEY}")

# Execute remote script via SSH (password will be prompted)
echo "Connecting to remote host (password required)..."
if [[ -n "${DEMO_SSH_PASSWORD:-}" ]]; then
    ssh_options=(-o StrictHostKeyChecking=yes -o NumberOfPasswordPrompts=1 \
        -o PreferredAuthentications=password,keyboard-interactive)
    export SSH_ASKPASS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bootstrap-ssh.sh"
    export SSH_ASKPASS_REQUIRE=force DEMO_SSH_ASKPASS=1
else
    ssh_options=()
    echo "Note: You will be prompted for the password by SSH"
fi
echo ""

# Remote script with embedded public key
if ssh ${ssh_options[@]+"${ssh_options[@]}"} -p "${SSH_PORT}" "${REMOTE_USER_HOST}" "bash -s" <<EOF
set -euo pipefail

PUBLIC_KEY=${ESCAPED_PUBLIC_KEY}
BACKUP_DIR="\${HOME}/.ssh/backup-\$(date +%Y%m%d-%H%M%S)"

# Create .ssh directory if not exists
if [[ ! -d "\${HOME}/.ssh" ]]; then
    mkdir -p "\${HOME}/.ssh"
    chmod 700 "\${HOME}/.ssh"
fi

# Backup existing authorized_keys
if [[ -f "\${HOME}/.ssh/authorized_keys" ]]; then
    mkdir -p "\${BACKUP_DIR}"
    cp "\${HOME}/.ssh/authorized_keys" "\${BACKUP_DIR}/authorized_keys"
    ORIGINAL_MODE=\$(stat -c '%a' "\${HOME}/.ssh/authorized_keys" 2>/dev/null || stat -f '%A' "\${HOME}/.ssh/authorized_keys" 2>/dev/null)
    echo "✓ Backed up authorized_keys to \${BACKUP_DIR}"
    echo "✓ Original mode: \${ORIGINAL_MODE}"
else
    ORIGINAL_MODE="600"
    echo "✓ No existing authorized_keys found"
fi

# Change mode to allow writing (if currently 400)
chmod 600 "\${HOME}/.ssh/authorized_keys" 2>/dev/null || true

# Check if key already exists
if [[ -f "\${HOME}/.ssh/authorized_keys" ]] && grep -qF "\${PUBLIC_KEY}" "\${HOME}/.ssh/authorized_keys"; then
    echo "✓ Public key already present"
else
    # Add public key
    echo "\${PUBLIC_KEY}" >> "\${HOME}/.ssh/authorized_keys"
    echo "✓ Public key added"
fi

# Restore original mode (or use 400 if was 400)
if [[ "\${ORIGINAL_MODE}" == "400" ]] || [[ "\${ORIGINAL_MODE}" == "0400" ]]; then
    chmod 400 "\${HOME}/.ssh/authorized_keys"
    echo "✓ Restored mode to 400"
else
    chmod 600 "\${HOME}/.ssh/authorized_keys"
    echo "✓ Set mode to 600"
fi

echo "✓ Bootstrap complete"
EOF
then
    echo ""
    echo "=== Verifying Passwordless Access ==="

    # Wait a moment for SSH to reload
    sleep 1

    # Verify passwordless access
    if ssh -o BatchMode=yes -o ConnectTimeout=5 -p "${SSH_PORT}" "${REMOTE_USER_HOST}" "echo '✓ Passwordless SSH access verified'" 2>/dev/null; then
        echo ""
        echo "=== Success ==="
        echo "SSH public key bootstrap complete!"
        echo "You can now connect without password:"
        echo "  ssh -p ${SSH_PORT} ${REMOTE_USER_HOST}"
        exit 0
    else
        echo "✗ Passwordless access verification failed" >&2
        echo "The key was added but SSH still requires password" >&2
        echo "This might be due to:" >&2
        echo "  - SSH server configuration (PubkeyAuthentication disabled)" >&2
        echo "  - File permissions (check ~/.ssh and ~/.ssh/authorized_keys)" >&2
        echo "  - SELinux context (run: restorecon -R ~/.ssh)" >&2
        exit 1
    fi
else
    echo ""
    echo "✗ Bootstrap failed" >&2
    echo "Check:" >&2
    echo "  - Password is correct" >&2
    echo "  - SSH connectivity: ssh -p ${SSH_PORT} ${REMOTE_USER_HOST}" >&2
    exit 1
fi
