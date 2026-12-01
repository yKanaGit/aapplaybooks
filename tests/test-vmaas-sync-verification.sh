#!/bin/bash
# Test script for VMaaS sync verification logic

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Test counter
TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

# Test function
test_case() {
    local name="$1"
    local expected="$2"
    local actual="$3"

    TESTS_RUN=$((TESTS_RUN + 1))

    if [[ "${actual}" == "${expected}" ]]; then
        echo -e "${GREEN}✓${NC} ${name}"
        TESTS_PASSED=$((TESTS_PASSED + 1))
        return 0
    else
        echo -e "${RED}✗${NC} ${name}"
        echo "  Expected: ${expected}"
        echo "  Actual:   ${actual}"
        TESTS_FAILED=$((TESTS_FAILED + 1))
        return 1
    fi
}

echo "=== VMaaS Sync Verification Tests ==="
echo ""

# Test 1: Normal sync (CVE 68997, repos 10)
echo "Test 1: Normal sync (CVE 68997, repos 10)"
LOG_SAMPLE_1="INFO:__main__:Fetched 68997 CVEs from VMaaS
INFO:__main__:Finished syncing CVE metadata
INFO:__main__:Fetched 10 repos, updated since 1970-01-01T00:00:00+00:00
INFO:__main__:VMaaS sync finished."

cve_count=$(echo "${LOG_SAMPLE_1}" | { grep -o 'Fetched [0-9]\+ CVEs from VMaaS' || true; } | tail -1 | { grep -o '[0-9]\+' || echo '0'; })
repo_count=$(echo "${LOG_SAMPLE_1}" | { grep -o 'Fetched [0-9]\+ repos' || true; } | tail -1 | { grep -o '[0-9]\+' || echo '0'; })
has_metadata=$(echo "${LOG_SAMPLE_1}" | { grep -c 'Finished syncing CVE metadata' ; true; })
has_finished=$(echo "${LOG_SAMPLE_1}" | { grep -c 'VMaaS sync finished' ; true; })

test_case "CVE count extraction" "68997" "${cve_count}"
test_case "Repo count extraction" "10" "${repo_count}"
test_case "Metadata marker" "1" "${has_metadata}"
test_case "Finished marker" "1" "${has_finished}"
echo ""

# Test 2: Differential sync (repos 0)
echo "Test 2: Differential sync (repos 0)"
LOG_SAMPLE_2="INFO:__main__:Fetched 5000 CVEs from VMaaS
INFO:__main__:Finished syncing CVE metadata
INFO:__main__:Fetched 0 repos, updated since 2026-12-01T00:00:00+00:00
INFO:__main__:VMaaS sync finished."

cve_count=$(echo "${LOG_SAMPLE_2}" | { grep -o 'Fetched [0-9]\+ CVEs from VMaaS' || true; } | tail -1 | { grep -o '[0-9]\+' || echo '0'; })
repo_count=$(echo "${LOG_SAMPLE_2}" | { grep -o 'Fetched [0-9]\+ repos' || true; } | tail -1 | { grep -o '[0-9]\+' || echo '0'; })
has_metadata=$(echo "${LOG_SAMPLE_2}" | { grep -c 'Finished syncing CVE metadata' ; true; })
has_finished=$(echo "${LOG_SAMPLE_2}" | { grep -c 'VMaaS sync finished' ; true; })

test_case "CVE count extraction (diff sync)" "5000" "${cve_count}"
test_case "Repo count extraction (diff sync, 0 repos)" "0" "${repo_count}"
test_case "Metadata marker (diff sync)" "1" "${has_metadata}"
test_case "Finished marker (diff sync)" "1" "${has_finished}"
echo ""

# Test 3: Sync failed
echo "Test 3: Sync failed"
LOG_SAMPLE_3="INFO:__main__:Starting VMaaS sync
ERROR:__main__:Failed to connect to VMaaS
ERROR:__main__:Sync failed"

cve_count=$(echo "${LOG_SAMPLE_3}" | { grep -o 'Fetched [0-9]\+ CVEs from VMaaS' || true; } | tail -1 | { grep -o '[0-9]\+' || echo '0'; })
has_metadata=$(echo "${LOG_SAMPLE_3}" | { grep -c 'Finished syncing CVE metadata' ; true; })
has_finished=$(echo "${LOG_SAMPLE_3}" | { grep -c 'VMaaS sync finished' ; true; })

test_case "CVE count (failed sync)" "0" "${cve_count}"
test_case "Metadata marker (failed sync)" "0" "${has_metadata}"
test_case "Finished marker (failed sync)" "0" "${has_finished}"
echo ""

# Test 4: Incomplete log (no finished marker)
echo "Test 4: Incomplete log (no finished marker)"
LOG_SAMPLE_4="INFO:__main__:Fetched 10000 CVEs from VMaaS
INFO:__main__:Finished syncing CVE metadata"

cve_count=$(echo "${LOG_SAMPLE_4}" | { grep -o 'Fetched [0-9]\+ CVEs from VMaaS' || true; } | tail -1 | { grep -o '[0-9]\+' || echo '0'; })
has_metadata=$(echo "${LOG_SAMPLE_4}" | { grep -c 'Finished syncing CVE metadata' ; true; })
has_finished=$(echo "${LOG_SAMPLE_4}" | { grep -c 'VMaaS sync finished' ; true; })

test_case "CVE count (incomplete)" "10000" "${cve_count}"
test_case "Metadata marker (incomplete)" "1" "${has_metadata}"
test_case "Finished marker (incomplete)" "0" "${has_finished}"
echo ""

# Test 5: Multiple sync runs in log
echo "Test 5: Multiple sync runs in log (should extract latest)"
LOG_SAMPLE_5="INFO:__main__:Fetched 1000 CVEs from VMaaS
INFO:__main__:Finished syncing CVE metadata
INFO:__main__:Fetched 5 repos, updated since 2026-11-01T00:00:00+00:00
INFO:__main__:VMaaS sync finished.
INFO:__main__:Fetched 2000 CVEs from VMaaS
INFO:__main__:Finished syncing CVE metadata
INFO:__main__:Fetched 8 repos, updated since 2026-12-01T00:00:00+00:00
INFO:__main__:VMaaS sync finished."

cve_count=$(echo "${LOG_SAMPLE_5}" | { grep -o 'Fetched [0-9]\+ CVEs from VMaaS' || true; } | tail -1 | { grep -o '[0-9]\+' || echo '0'; })
repo_count=$(echo "${LOG_SAMPLE_5}" | { grep -o 'Fetched [0-9]\+ repos' || true; } | tail -1 | { grep -o '[0-9]\+' || echo '0'; })

test_case "Latest CVE count" "2000" "${cve_count}"
test_case "Latest repo count" "8" "${repo_count}"
echo ""

# Test 6: Reposcan task completion detection
echo "Test 6: Reposcan task completion detection"
REPOSCAN_LOG_1="Import repositories from Katello + Sync repositories + Sync CVE map task request ignored. Another task already in progress."
REPOSCAN_LOG_2="Import repositories from Katello + Sync repositories + Sync CVE map task finished: ['OK, OK, OK', 'OK', 'OK', 'SKIPPED']."

task_in_progress=$(echo "${REPOSCAN_LOG_1}" | { grep -c 'Another task already in progress' ; true; })
task_finished=$(echo "${REPOSCAN_LOG_2}" | { grep -c 'task finished' ; true; })

test_case "Reposcan task in progress detection" "1" "${task_in_progress}"
test_case "Reposcan task finished detection" "1" "${task_finished}"
echo ""

# Summary
echo "=== Test Summary ==="
echo "Tests run:    ${TESTS_RUN}"
echo -e "Tests passed: ${GREEN}${TESTS_PASSED}${NC}"
if [[ ${TESTS_FAILED} -gt 0 ]]; then
    echo -e "Tests failed: ${RED}${TESTS_FAILED}${NC}"
    exit 1
else
    echo -e "Tests failed: ${GREEN}0${NC}"
    echo ""
    echo -e "${GREEN}All tests passed!${NC}"
    exit 0
fi
