#!/bin/bash
# Test script for RHEL-Patch-Demo-Reset playbook logic verification

set -euo pipefail

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

test_case() {
    local name="$1"
    local test_func="$2"

    TESTS_RUN=$((TESTS_RUN + 1))

    if ${test_func}; then
        echo -e "${GREEN}✓${NC} ${name}"
        TESTS_PASSED=$((TESTS_PASSED + 1))
        return 0
    else
        echo -e "${RED}✗${NC} ${name}"
        TESTS_FAILED=$((TESTS_FAILED + 1))
        return 1
    fi
}

echo "=== RHEL-Patch-Demo-Reset Playbook Logic Tests ==="
echo ""

# Test 1: Verify playbook uses Version ID directly
test_version_id_usage() {
    # Check that the playbook uses content_view_versions/{id} endpoint
    grep -q 'content_view_versions/{{ _cvv_id }}' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml && \
    grep -q 'content_view_versions/{{ _dev_cvv.id }}' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml
}

echo "Test 1: Version ID direct usage"
test_case "Uses Version ID endpoints" test_version_id_usage
echo ""

# Test 2: Verify retry logic exists for promotion verification
test_retry_logic() {
    grep -A 20 'Verify promotion result' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'retries:' && \
    grep -A 20 'Verify promotion result' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'delay:' && \
    grep -A 20 'Verify promotion result' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'until:'
}

echo "Test 2: Retry logic for API propagation"
test_case "Has retries and delay" test_retry_logic
echo ""

# Test 3: Verify empty array protection in assertions
test_empty_array_protection() {
    # Check that assertions verify json.environments exists before accessing
    grep -A 10 'Validate QA has v{{ reset_version }}' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'cvv_verify_response.json.environments is defined'
}

echo "Test 3: Empty array protection"
test_case "Checks environments is defined" test_empty_array_protection
echo ""

# Test 4: Verify no hardcoded v3.0 or v4.0 in task names
test_no_hardcoded_versions() {
    # Should use {{ reset_version }} or {{ expected_dev_version }}
    ! grep -E 'name:.*v[34]\.0' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml
}

echo "Test 4: Dynamic version in task names"
test_case "No hardcoded v3.0 or v4.0" test_no_hardcoded_versions
echo ""

# Test 5: Verify final validation uses Version ID
test_final_validation() {
    grep -A 5 'Verify Content View.*environments after reset' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'content_view_versions/{{ _'
}

echo "Test 5: Final validation uses Version ID"
test_case "Final validation endpoint" test_final_validation
echo ""

# Test 6: Verify error messages include expected vs actual
test_error_messages() {
    grep -A 10 'fail_msg:' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'Expected:' && \
    grep -A 10 'fail_msg:' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'Actual:'
}

echo "Test 6: Error messages include expected vs actual"
test_case "Has Expected and Actual in error messages" test_error_messages
echo ""

# Test 7: Verify Dev and Prod protection in assertions
test_dev_prod_protection() {
    grep -A 20 'Validate Dev and Prod unchanged' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'dev_environment' && \
    grep -A 20 'Validate Dev and Prod unchanged' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'prod_environment'
}

echo "Test 7: Dev and Prod protection"
test_case "Validates Dev and Prod unchanged" test_dev_prod_protection
echo ""

# Test 8: Verify until condition for retry
test_until_condition() {
    grep -A 25 'Verify promotion result' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'until:' && \
    grep -A 25 'Verify promotion result' /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml | \
    grep -q 'target_lifecycle_environment in'
}

echo "Test 8: Until condition for retry"
test_case "Has until condition checking QA environment" test_until_condition
echo ""

# Test 9: Verify ansible syntax
test_ansible_syntax() {
    ansible-playbook --syntax-check /Users/ykanayam/aapplaybooks/rhel-patch-demo-reset.yml >/dev/null 2>&1
}

echo "Test 9: Ansible syntax check"
test_case "Playbook syntax is valid" test_ansible_syntax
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
