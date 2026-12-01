#!/bin/bash
# Red Hat Demo Environment Setup Master Script
#
# This script orchestrates the complete setup of:
# - Lightspeed in Satellite vulnerability notification demo
# - EDA patch automation demo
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
NC='\033[0m'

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
    echo -e "\n${CYAN}=== Phase ${phase}: ${message} ===${NC}" | tee -a "${LOG_FILE}" >&2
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
trap 'log_error "Setup failed at line $LINENO. Check log: ${LOG_FILE}"; exit 1' ERR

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

# Configuration file paths
LIGHTSPEED_ENV="${SCRIPT_DIR}/lightspeed.env"
CREDENTIALS_ENV="${SCRIPT_DIR}/.credentials.env"
PHASE_FILE=""
EDA_CREDENTIALS=""

# Phase tracking - per RHDP environment
get_rhdp_id() {
    if [[ -f "${LIGHTSPEED_ENV}" ]]; then
        grep "BASTION_HOST=" "${LIGHTSPEED_ENV}" | cut -d= -f2 | sed 's/ansible-1\.//' || echo ""
    else
        echo ""
    fi
}

init_phase_tracking() {
    local rhdp_id=$(get_rhdp_id)
    if [[ -n "${rhdp_id}" ]]; then
        PHASE_FILE="${SCRIPT_DIR}/.setup-phase-${rhdp_id}"
        EDA_CREDENTIALS="${SCRIPT_DIR}/.eda-credentials-${rhdp_id}.env"
    else
        PHASE_FILE="${SCRIPT_DIR}/.setup-phase"
        EDA_CREDENTIALS="${SCRIPT_DIR}/.eda-credentials.env"
    fi
}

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
}

get_last_complete_phase() {
    if [[ -f "${PHASE_FILE}" ]]; then
        cat "${PHASE_FILE}"
    else
        echo ""
    fi
}

# Load existing credentials if available
load_credentials() {
    if [[ -f "${LIGHTSPEED_ENV}" ]]; then
        set -a
        # shellcheck disable=SC1090
        source "${LIGHTSPEED_ENV}"
        set +a
        log_info "Loaded ${LIGHTSPEED_ENV}"
    fi

    if [[ -f "${CREDENTIALS_ENV}" ]]; then
        set -a
        # shellcheck disable=SC1090
        source "${CREDENTIALS_ENV}"
        set +a
        log_info "Loaded ${CREDENTIALS_ENV}"
    fi
}

# Collect credentials (interactive)
collect_credentials() {
    log_phase "0" "Collecting credentials"

    if ${DRY_RUN} || ${VERIFY_MODE}; then
        log_info "Using existing credentials"
        load_credentials

        if [[ ! -f "${LIGHTSPEED_ENV}" ]] || [[ ! -f "${CREDENTIALS_ENV}" ]]; then
            log_error "Credentials not found. Run without --dry-run or --verify first."
            exit 1
        fi
        return
    fi

    # Check if resuming with existing credentials
    if [[ -f "${LIGHTSPEED_ENV}" ]] && [[ -f "${CREDENTIALS_ENV}" ]]; then
        log_info "Found existing credentials"
        read -p "Use existing credentials? (Y/n): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Nn]$ ]]; then
            load_credentials
            log_success "Using existing credentials"
            return
        fi
    fi

    echo ""
    echo "This script will guide you through the demo environment setup."
    echo "Please have the following information ready:"
    echo "  - RHDP environment details (domain)"
    echo "  - Satellite admin password"
    echo "  - AAP OAuth2 token"
    echo "  - Slack incoming webhook URL"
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
    SATELLITE_SSH_USER="ec2-user"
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

    # Slack Webhook (single URL for both demos)
    read -p "Enter Slack webhook URL: " SLACK_WEBHOOK_URL
    if [[ -z "${SLACK_WEBHOOK_URL}" ]]; then
        log_warning "Slack webhook not provided (optional)"
    fi

    # Generate or reuse webhook token
    if [[ -f "${CREDENTIALS_ENV}" ]] && grep -q "WEBHOOK_TOKEN=" "${CREDENTIALS_ENV}" 2>/dev/null; then
        WEBHOOK_TOKEN=$(grep "WEBHOOK_TOKEN=" "${CREDENTIALS_ENV}" | cut -d= -f2)
        log_info "Reusing existing webhook token"
    else
        WEBHOOK_TOKEN=$(openssl rand -hex 32)
        log_info "Generated new webhook token"
    fi

    # Insights SSH user (default ec2-user)
    INSIGHTS_SSH_USER="ec2-user"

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
SATELLITE_SSH_USER=${SATELLITE_SSH_USER}

# Insights SSH User
INSIGHTS_SSH_USER=${INSIGHTS_SSH_USER}

# SSH Key
SSH_KEY_PATH=${SSH_KEY_PATH}
EOF

    log_success "Created ${LIGHTSPEED_ENV}"

    # Save credentials (sensitive, Git-ignored)
    cat > "${CREDENTIALS_ENV}" <<EOF
# Generated by setup-demo.sh - DO NOT COMMIT
# Credentials for RHDP environment: ${RHDP_DOMAIN}

# Satellite
SATELLITE_URL=${SATELLITE_URL}
SATELLITE_USERNAME=${SATELLITE_USER}
SATELLITE_PASSWORD=${SATELLITE_PASSWORD}
SATELLITE_ORGANIZATION_ID=1

# AAP
AAP_URL=${AAP_URL}
AAP_TOKEN=${AAP_TOKEN}

# Slack
SLACK_WEBHOOK_URL=${SLACK_WEBHOOK_URL}

# EDA Webhook
WEBHOOK_TOKEN=${WEBHOOK_TOKEN}

# Lightspeed (uses Satellite password)
LIGHTSPEED_TOKEN=${SATELLITE_PASSWORD}
EOF

    chmod 600 "${CREDENTIALS_ENV}"
    log_success "Created ${CREDENTIALS_ENV} (permissions: 600)"

    # Initialize phase tracking for this environment
    init_phase_tracking

    # Export for current session
    set -a
    # shellcheck disable=SC1090
    source "${LIGHTSPEED_ENV}"
    # shellcheck disable=SC1090
    source "${CREDENTIALS_ENV}"
    set +a

    log_success "Credentials collected and configured"
}

# Phase 0: Mac environment preparation
phase0_mac_environment() {
    if ! should_run_phase 0; then
        return
    fi

    log_phase "0" "Mac environment preparation"

    # Check Python
    if ! command -v python3 &> /dev/null; then
        log_error "Python 3 not found. Please install Python 3.9+"
        exit 1
    fi
    log_success "Python 3: $(python3 --version)"

    # Check required commands
    for cmd in jq git ssh openssl; do
        if ! command -v "${cmd}" &> /dev/null; then
            log_error "Required command not found: ${cmd}"
            exit 1
        fi
    done
    log_success "Required commands available"

    if ${DRY_RUN}; then
        log_info "Dry-run: Skipping Python venv creation"
    else
        # Create Python virtual environment if not exists
        if [[ ! -d "${SCRIPT_DIR}/.venv" ]]; then
            log_info "Creating Python virtual environment..."
            python3 -m venv "${SCRIPT_DIR}/.venv"
            log_success "Created .venv"
        else
            log_info "Python virtual environment already exists"
        fi

        # Install requirements
        log_info "Installing Python dependencies..."
        # shellcheck disable=SC1091
        source "${SCRIPT_DIR}/.venv/bin/activate"
        pip install --quiet --upgrade pip
        pip install --quiet -r "${SCRIPT_DIR}/requirements.txt"
        log_success "Python dependencies installed"
    fi

    mark_phase_complete 0
    mark_phase_complete 0
    log_success "Phase 0 complete"
}

# Phase 1: SSH access setup
phase1_ssh_access() {
    if ! should_run_phase 1; then
        return
    fi

    log_phase "1" "SSH access setup"

    if ${DRY_RUN}; then
        log_info "Dry-run: Would execute bootstrap-ssh.sh"
        log_info "Command: ./bootstrap-ssh.sh -i ${SSH_KEY_PATH} -p ${BASTION_PORT} ${BASTION_USER}@${BASTION_HOST}"
    else
        log_info "Setting up SSH key authentication..."
        "${SCRIPT_DIR}/bootstrap-ssh.sh" -i "${SSH_KEY_PATH}" -p "${BASTION_PORT}" "${BASTION_USER}@${BASTION_HOST}"
        log_success "SSH access configured"

        # Verify SSH connection
        log_info "Verifying SSH connection..."
        if ssh -p "${BASTION_PORT}" -o BatchMode=yes -o ConnectTimeout=10 "${BASTION_USER}@${BASTION_HOST}" "echo 'SSH OK'" &>/dev/null; then
            log_success "SSH connection verified"
        else
            log_error "SSH connection verification failed"
            exit 1
        fi
    fi

    mark_phase_complete 1
    log_success "Phase 1 complete"
}

# Phase 2: Lightspeed on Satellite setup
phase2_lightspeed() {
    if ! should_run_phase 2; then
        return
    fi

    log_phase "2" "Lightspeed on Satellite setup"

    if ${DRY_RUN}; then
        log_info "Dry-run: Would execute setup-lightspeed-simple.sh precheck"
        log_info "Dry-run: Would execute setup-lightspeed-simple.sh setup"
    else
        # Precheck
        log_info "Running Lightspeed precheck..."
        "${SCRIPT_DIR}/setup-lightspeed-simple.sh" "${LIGHTSPEED_ENV}" precheck

        # Setup
        log_info "Installing Lightspeed on Satellite (this may take 10-15 minutes)..."
        "${SCRIPT_DIR}/setup-lightspeed-simple.sh" "${LIGHTSPEED_ENV}" setup
        log_success "Lightspeed setup complete"
    fi

    mark_phase_complete 2
    log_success "Phase 2 complete"
}

# Phase 3: Content View and demo configuration
phase3_content_view() {
    if ! should_run_phase 3; then
        return
    fi

    log_phase "3" "Content View and demo configuration"

    if ${DRY_RUN}; then
        log_info "Dry-run: Would execute setup-patch-demo.sh dry-run"
        "${SCRIPT_DIR}/setup-patch-demo.sh" "${LIGHTSPEED_ENV}" dry-run
    else
        log_info "Creating Content View and demo configuration..."
        "${SCRIPT_DIR}/setup-patch-demo.sh" "${LIGHTSPEED_ENV}" setup
        log_success "Content View configured"
    fi

    mark_phase_complete 3
    log_success "Phase 3 complete"
}

# Phase 4: AAP resources setup
phase4_aap_resources() {
    if ! should_run_phase 4; then
        return
    fi

    log_phase "4" "AAP resources setup"

    # Export required environment variables
    export SATELLITE_URL
    export SATELLITE_USERNAME
    export SATELLITE_PASSWORD
    export SATELLITE_ORGANIZATION_ID
    export AAP_URL
    export AAP_TOKEN

    if ${DRY_RUN}; then
        log_info "Dry-run: Would create AAP resources"
        log_info "  - Project: RHEL-Patch-Demo"
        log_info "  - Credentials: Satellite Lightspeed API, Slack Webhook"
        log_info "  - Job Templates: Vulnerability Report, EDA Patch Workflow"
        log_info "  - Workflow: RHEL-Patch-EDA-Workflow"
    else
        # Note: restore-demo.sh requires interactive confirmation
        # For now, skip restore-demo.sh and use individual scripts
        log_warning "Skipping restore-demo.sh (requires manual AAP Project setup)"
        log_info "Please create AAP Project 'RHEL-Patch-Demo' manually or use restore-demo.sh separately"

    mark_phase_complete 4
        # Vulnerability Report Job Templates
        log_info "Creating vulnerability report Job Templates..."
        "${SCRIPT_DIR}/setup-vulnerability-report.py" "${LIGHTSPEED_ENV}"
        log_success "Vulnerability report templates created"

        # EDA Patch Workflow
        log_info "Creating EDA patch workflow..."
        "${SCRIPT_DIR}/setup-eda-patch-workflow.py" "${LIGHTSPEED_ENV}"
        log_success "EDA patch workflow created"

        # Content View Promote Job
        log_info "Creating Content View promote Job..."
        "${SCRIPT_DIR}/setup-content-view-promote.py" "${LIGHTSPEED_ENV}"
        log_success "Content View promote Job created"

        # Patch Demo Reset Job
        log_info "Creating patch demo reset Job..."
        "${SCRIPT_DIR}/setup-patch-demo-reset.py" "${LIGHTSPEED_ENV}"
        log_success "Patch demo reset Job created"
    fi

    mark_phase_complete 4
    log_success "Phase 4 complete"
}

# Phase 5: EDA rulebook environment setup
phase5_eda_rulebook() {
    if ! should_run_phase 5; then
        return
    fi

    log_phase "5" "EDA rulebook environment setup"

    if ${DRY_RUN}; then
        log_info "Dry-run: Would execute setup-eda-rulebook.sh precheck"
        log_info "Dry-run: Would execute setup-eda-rulebook.sh setup"
        log_info "Dry-run: Would execute setup-eda-rulebook.sh deploy"
    else
    mark_phase_complete 5
        # Precheck
        log_info "Running EDA environment precheck..."
        "${SCRIPT_DIR}/setup-eda-rulebook.sh" "${LIGHTSPEED_ENV}" precheck

        # Setup
        log_info "Setting up EDA environment (Python 3.11, Java 17, ansible-rulebook)..."
        "${SCRIPT_DIR}/setup-eda-rulebook.sh" "${LIGHTSPEED_ENV}" setup
        log_success "EDA environment setup complete"

        # Deploy rulebook
        export SATELLITE_URL
        export SATELLITE_USERNAME
        export SATELLITE_PASSWORD
        log_info "Deploying rulebook configuration..."
        "${SCRIPT_DIR}/setup-eda-rulebook.sh" "${LIGHTSPEED_ENV}" deploy
        log_success "Rulebook deployed"

        # Save EDA credentials for later use
        cat > "${EDA_CREDENTIALS}" <<EOF
# EDA Rulebook Credentials
# Source this file before running: cd ~/eda-demo && ./manage-rulebook.sh start

export AAP_URL=${AAP_URL}
export AAP_TOKEN=${AAP_TOKEN}
export WEBHOOK_TOKEN=${WEBHOOK_TOKEN}
EOF
        chmod 600 "${EDA_CREDENTIALS}"
        log_success "EDA credentials saved to ${EDA_CREDENTIALS}"

        log_info "To start rulebook later:"
        log_info "  ssh ${BASTION_USER}@${BASTION_HOST}"
        log_info "  source ${EDA_CREDENTIALS}"
        log_info "  cd ~/eda-demo && ./manage-rulebook.sh start"
    fi

    mark_phase_complete 5
    mark_phase_complete 7
    log_success "Phase 5 complete"
}

# Phase 6: Satellite webhook configuration
phase6_satellite_webhook() {
    if ! should_run_phase 6; then
        return
    fi

    log_phase "6" "Satellite webhook configuration"

    export SATELLITE_URL
    export SATELLITE_USERNAME
    export SATELLITE_PASSWORD
    export WEBHOOK_TOKEN

    if ${DRY_RUN}; then
        log_info "Dry-run: Would execute setup-satellite-webhook.py"
    else
        log_info "Creating Satellite webhook..."
        "${SCRIPT_DIR}/setup-satellite-webhook.py" "${LIGHTSPEED_ENV}"
        log_success "Satellite webhook configured"
    fi

    mark_phase_complete 6
    log_success "Phase 6 complete"
}

# Phase 7: Final verification
phase7_verification() {
    if ! should_run_phase 7; then
        return
    fi

    log_phase "7" "Final verification"

    log_info "Verifying demo environment..."

    # Check lightspeed.env
    if [[ -f "${LIGHTSPEED_ENV}" ]]; then
        log_success "lightspeed.env exists"
    else
        log_error "lightspeed.env not found"
    fi

    # Check credentials.env
    if [[ -f "${CREDENTIALS_ENV}" ]]; then
        log_success ".credentials.env exists"
    else
        log_error ".credentials.env not found"
    fi

    # Verify SSH access
    if ssh -p "${BASTION_PORT}" -o BatchMode=yes -o ConnectTimeout=10 "${BASTION_USER}@${BASTION_HOST}" "echo 'OK'" &>/dev/null; then
        log_success "SSH access to ${BASTION_HOST}"
    else
        log_warning "SSH access verification skipped or failed"
    fi

    # Note: Full verification requires actual API calls
    # For dry-run/verify mode, we skip actual verification
    if ${DRY_RUN} || ${VERIFY_MODE}; then
        log_info "Skipping detailed verification in dry-run/verify mode"
    else
        log_info "Demo environment setup complete!"
        log_info ""
        log_info "Next steps:"
        log_info "1. Start EDA rulebook:"
        log_info "   ssh ${BASTION_USER}@${BASTION_HOST}"
        log_info "   source $(basename ${EDA_CREDENTIALS})"
        log_info "   cd ~/eda-demo && ./manage-rulebook.sh start"
        log_info ""
        log_info "2. Test vulnerability report (AAP GUI):"
        log_info "   Job Template: RHEL-Vulnerability-Report"
        log_info ""
        log_info "3. Test EDA patch automation (AAP GUI):"
        log_info "   Job Template: RHEL-Content-View-Promote"
        log_info "   Mode: promote"
    fi

    mark_phase_complete 7
    log_success "Phase 7 complete"
}

# Main execution
main() {
    local start_time=$SECONDS

    # Collect credentials first
    collect_credentials

    # Initialize phase tracking after credentials are loaded
    init_phase_tracking

    # Check if resuming
    LAST_PHASE=$(get_last_complete_phase)
    if [[ -n "${LAST_PHASE}" ]] && [[ -z "${FROM_PHASE}" ]] && ! ${DRY_RUN} && ! ${VERIFY_MODE}; then
        log_info "Previous setup completed through Phase ${LAST_PHASE}"
        read -p "Resume from Phase $((LAST_PHASE + 1))? (y/N): " -n 1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            FROM_PHASE=$((LAST_PHASE + 1))
        fi
    fi

    # Execute phases
    phase0_mac_environment
    phase1_ssh_access
    phase2_lightspeed
    phase3_content_view
    phase4_aap_resources
    phase5_eda_rulebook
    phase6_satellite_webhook
    phase7_verification

    local duration=$((SECONDS - start_time))
    log_success "Demo environment setup complete!"
    log_info "Total execution time: ${duration} seconds"
    log_info "Log file: ${LOG_FILE}"
}

main "$@"
