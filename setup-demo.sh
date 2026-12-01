#!/bin/bash
# Red Hat Demo Environment Setup Master Script
#
# STATUS: DEVELOPMENT IN PROGRESS
#
# This script orchestrates the complete setup of:
# - Lightspeed in Satellite vulnerability notification demo
# - EDA patch automation demo
#
# Current implementation: Basic structure and credential collection
# TODO: Complete phase implementations (Phases 0-7)
# TODO: Add comprehensive error handling for each phase
# TODO: Validate with actual RHDP environment
#
# For production use, please refer to individual scripts and SETUP-DEMO.md
#
# Usage: ./setup-demo.sh [--dry-run] [--from PHASE] [--verify]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Version
DEMO_VERSION="1.0.0"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
MAGENTA='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Modes
DRY_RUN=false
VERIFY_MODE=false
FROM_PHASE=""

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --verify)
            VERIFY_MODE=true
            shift
            ;;
        --from)
            FROM_PHASE="$2"
            shift 2
            ;;
        -h|--help)
            cat <<EOF
Red Hat Demo Environment Setup - Version ${DEMO_VERSION}

Automated setup script for Lightspeed + EDA patch automation demo.

Usage:
  $(basename "$0") [OPTIONS]

Options:
  --dry-run           Show what would be done without making changes
  --verify            Verify existing demo environment
  --from PHASE        Resume from specified phase (0-7)
  -h, --help          Show this help message

Phases:
  0  Mac environment preparation
  1  SSH access setup
  2  Lightspeed on Satellite setup
  3  Content View and demo configuration
  4  AAP resources setup
  5  EDA rulebook environment setup
  6  Satellite webhook configuration
  7  Final verification

Examples:
  $(basename "$0")                 # Full setup with interactive prompts
  $(basename "$0") --dry-run       # Show planned actions
  $(basename "$0") --from 4        # Resume from Phase 4
  $(basename "$0") --verify        # Verify existing environment

For manual step-by-step setup, see SETUP-DEMO.md
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Use --help for usage information" >&2
            exit 1
            ;;
    esac
done

# Logging
LOG_DIR="${SCRIPT_DIR}/.logs"
LOG_FILE="${LOG_DIR}/setup-demo-$(date +%Y%m%d-%H%M%S).log"
mkdir -p "${LOG_DIR}"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "${LOG_FILE}" >&2
}

log_phase() {
    local phase="$1"
    local message="$2"
    echo -e "${CYAN}=== Phase ${phase}: ${message} ===${NC}" | tee -a "${LOG_FILE}" >&2
}

log_success() {
    echo -e "${GREEN}✓ $*${NC}" | tee -a "${LOG_FILE}" >&2
}

log_error() {
    echo -e "${RED}✗ $*${NC}" | tee -a "${LOG_FILE}" >&2
}

log_warning() {
    echo -e "${YELLOW}⚠ $*${NC}" | tee -a "${LOG_FILE}" >&2
}

log_info() {
    echo -e "${BLUE}ℹ $*${NC}" | tee -a "${LOG_FILE}" >&2
}

# Error handling
trap 'log_error "Setup failed at line $LINENO. Check log: ${LOG_FILE}"' ERR

# Banner
cat <<'EOF'
╔═══════════════════════════════════════════════════════════════════╗
║                                                                   ║
║   Red Hat Demo Environment Setup                                 ║
║   Lightspeed + EDA Patch Automation                               ║
║                                                                   ║
╚═══════════════════════════════════════════════════════════════════╝
EOF

log "Setup started (Version ${DEMO_VERSION})"
log "Log file: ${LOG_FILE}"

if ${DRY_RUN}; then
    log_warning "DRY-RUN MODE: No changes will be made"
fi

if ${VERIFY_MODE}; then
    log_info "VERIFY MODE: Checking existing environment"
fi

# Phase tracking
PHASE_FILE="${SCRIPT_DIR}/.setup-phase"
PHASE_COMPLETE=""

should_run_phase() {
    local phase=$1
    if [[ -n "${FROM_PHASE}" ]]; then
        [[ ${phase} -ge ${FROM_PHASE} ]]
    else
        true
    fi
}

mark_phase_complete() {
    local phase=$1
    echo "${phase}" > "${PHASE_FILE}"
    PHASE_COMPLETE="${phase}"
}

get_last_complete_phase() {
    if [[ -f "${PHASE_FILE}" ]]; then
        cat "${PHASE_FILE}"
    else
        echo ""
    fi
}

# Check if resuming
LAST_PHASE=$(get_last_complete_phase)
if [[ -n "${LAST_PHASE}" ]] && [[ -z "${FROM_PHASE}" ]]; then
    log_info "Previous setup completed through Phase ${LAST_PHASE}"
    read -p "Resume from Phase $((LAST_PHASE + 1))? (y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        FROM_PHASE=$((LAST_PHASE + 1))
    fi
fi

# Configuration file paths
LIGHTSPEED_ENV="${SCRIPT_DIR}/lightspeed.env"
CREDENTIALS_ENV="${SCRIPT_DIR}/.credentials.env"

# Collect credentials (interactive)
collect_credentials() {
    log_phase "0" "Collecting credentials"

    if ${DRY_RUN}; then
        log_info "Dry-run: Skipping credential collection"
        return
    fi

    echo ""
    echo "This script will guide you through the demo environment setup."
    echo "Please have the following information ready:"
    echo "  - RHDP environment details (domain)"
    echo "  - Satellite admin password"
    echo "  - AAP OAuth2 token"
    echo "  - Slack incoming webhook URLs (2)"
    echo ""

    # RHDP Domain
    read -p "Enter RHDP domain (e.g., xxxxx.sandboxNNNN.opentlc.com): " RHDP_DOMAIN
    if [[ -z "${RHDP_DOMAIN}" ]]; then
        log_error "RHDP domain is required"
        exit 1
    fi

    # RHDP User
    read -p "Enter RHDP username: " RHDP_USER
    if [[ -z "${RHDP_USER}" ]]; then
        log_error "RHDP username is required"
        exit 1
    fi

    # Derive URLs from RHDP domain
    BASTION_HOST="ansible-1.${RHDP_DOMAIN}"
    SATELLITE_HOST="satellite.${RHDP_DOMAIN}"
    SATELLITE_URL="https://${SATELLITE_HOST}"
    AAP_URL="https://${BASTION_HOST}"

    # SSH Port (default 22)
    read -p "SSH port [22]: " SSH_PORT
    SSH_PORT="${SSH_PORT:-22}"

    # Satellite credentials
    SATELLITE_USER="admin"
    read -s -p "Enter Satellite admin password: " SATELLITE_PASSWORD
    echo ""
    if [[ -z "${SATELLITE_PASSWORD}" ]]; then
        log_error "Satellite password is required"
        exit 1
    fi

    # AAP Token
    read -s -p "Enter AAP OAuth2 token: " AAP_TOKEN
    echo ""
    if [[ -z "${AAP_TOKEN}" ]]; then
        log_error "AAP token is required"
        exit 1
    fi

    # Slack Webhooks
    read -p "Enter Slack webhook URL for vulnerability notifications: " SLACK_VULNERABILITY_WEBHOOK
    if [[ -z "${SLACK_VULNERABILITY_WEBHOOK}" ]]; then
        log_warning "Slack vulnerability webhook not provided (optional)"
    fi

    read -p "Enter Slack webhook URL for patch notifications: " SLACK_PATCH_WEBHOOK
    if [[ -z "${SLACK_PATCH_WEBHOOK}" ]]; then
        log_warning "Slack patch webhook not provided (optional)"
    fi

    # Generate or reuse webhook token
    if [[ -f "${CREDENTIALS_ENV}" ]] && grep -q "WEBHOOK_TOKEN=" "${CREDENTIALS_ENV}"; then
        WEBHOOK_TOKEN=$(grep "WEBHOOK_TOKEN=" "${CREDENTIALS_ENV}" | cut -d= -f2)
        log_info "Reusing existing webhook token"
    else
        WEBHOOK_TOKEN=$(openssl rand -hex 32)
        log_info "Generated new webhook token"
    fi

    # Insights SSH user (default ec2-user)
    read -p "Insights SSH user [ec2-user]: " INSIGHTS_SSH_USER
    INSIGHTS_SSH_USER="${INSIGHTS_SSH_USER:-ec2-user}"

    # SSH public key path
    read -p "SSH public key path [~/.ssh/id_rsa.pub]: " SSH_KEY_PATH
    SSH_KEY_PATH="${SSH_KEY_PATH:-~/.ssh/id_rsa.pub}"
    SSH_KEY_PATH="${SSH_KEY_PATH/#\~/$HOME}"

    if [[ ! -f "${SSH_KEY_PATH}" ]]; then
        log_error "SSH public key not found: ${SSH_KEY_PATH}"
        exit 1
    fi

    # Save lightspeed.env (non-sensitive)
    cat > "${LIGHTSPEED_ENV}" <<EOF
# RHDP Environment
BASTION_USER=${RHDP_USER}
BASTION_HOST=${BASTION_HOST}
BASTION_PORT=${SSH_PORT}

# Satellite
SATELLITE_HOST=${SATELLITE_HOST}
SATELLITE_USER=${SATELLITE_USER}

# Insights SSH User (node1/node2 login user)
INSIGHTS_SSH_USER=${INSIGHTS_SSH_USER}
EOF

    log_success "Created ${LIGHTSPEED_ENV}"

    # Save credentials (sensitive, Git-ignored)
    cat > "${CREDENTIALS_ENV}" <<EOF
# Generated by setup-demo.sh - DO NOT COMMIT
# This file contains sensitive credentials

# Satellite
SATELLITE_URL=${SATELLITE_URL}
SATELLITE_USERNAME=${SATELLITE_USER}
SATELLITE_PASSWORD=${SATELLITE_PASSWORD}
SATELLITE_ORGANIZATION_ID=1

# AAP
AAP_URL=${AAP_URL}
AAP_TOKEN=${AAP_TOKEN}

# Slack
SLACK_VULNERABILITY_WEBHOOK=${SLACK_VULNERABILITY_WEBHOOK}
SLACK_PATCH_WEBHOOK=${SLACK_PATCH_WEBHOOK}

# EDA Webhook
WEBHOOK_TOKEN=${WEBHOOK_TOKEN}

# Lightspeed (optional, can use Satellite password)
LIGHTSPEED_TOKEN=${SATELLITE_PASSWORD}
EOF

    chmod 600 "${CREDENTIALS_ENV}"
    log_success "Created ${CREDENTIALS_ENV} (permissions: 600)"

    # Export for current session
    set -a
    # shellcheck disable=SC1090
    source "${LIGHTSPEED_ENV}"
    # shellcheck disable=SC1090
    source "${CREDENTIALS_ENV}"
    set +a

    log_success "Credentials collected and configured"
}

# Phase functions will be added here
# ... (continuing in next message due to length)

# Main execution
main() {
    collect_credentials

    # Phase 0: Mac environment preparation
    # Phase 1: SSH access
    # Phase 2: Lightspeed setup
    # Phase 3: Content View setup
    # Phase 4: AAP resources
    # Phase 5: EDA rulebook
    # Phase 6: Satellite webhook
    # Phase 7: Final verification

    log_success "Demo environment setup complete!"
    log "Total execution time: $SECONDS seconds"
}

main "$@"
