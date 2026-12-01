#!/bin/bash
# Test script for JSON validation helpers in setup-patch-demo.sh

set -euo pipefail

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

# Source the JSON validation helpers from setup-patch-demo.sh
# Extract only the helper functions
is_valid_json_array() {
    local json="$1"
    # Check if input is valid JSON and is an array type
    if ! echo "${json}" | jq -e '. | type == "array"' >/dev/null 2>&1; then
        return 1
    fi
    return 0
}

is_empty_json_array() {
    local json="$1"
    # Validate JSON first
    if ! is_valid_json_array "${json}"; then
        return 1  # Not a valid array, treat as error (not empty)
    fi
    # Check if array has zero elements
    local count
    count=$(echo "${json}" | jq '. | length' 2>/dev/null || echo "-1")
    if [[ "${count}" == "0" ]]; then
        return 0  # Empty array
    fi
    return 1  # Non-empty array
}

has_json_elements() {
    local json="$1"
    # Validate JSON and check if it has elements
    if ! is_valid_json_array "${json}"; then
        return 1  # Not a valid array
    fi
    local count
    count=$(echo "${json}" | jq '. | length' 2>/dev/null || echo "0")
    if [[ "${count}" -gt 0 ]]; then
        return 0  # Has elements
    fi
    return 1  # Empty
}

# Test helper
test_case() {
    local name="$1"
    local test_func="$2"
    local input="$3"
    local expected_result="$4"  # "true" or "false"

    TESTS_RUN=$((TESTS_RUN + 1))

    if ${test_func} "${input}"; then
        actual="true"
    else
        actual="false"
    fi

    if [[ "${actual}" == "${expected_result}" ]]; then
        echo -e "${GREEN}✓${NC} ${name}"
        TESTS_PASSED=$((TESTS_PASSED + 1))
        return 0
    else
        echo -e "${RED}✗${NC} ${name}"
        echo "  Expected: ${expected_result}"
        echo "  Actual:   ${actual}"
        echo "  Input:    ${input}"
        TESTS_FAILED=$((TESTS_FAILED + 1))
        return 1
    fi
}

echo "=== JSON Validation Tests ==="
echo ""

# Test 1: Empty array (compact)
echo "Test 1: Empty array (compact)"
test_case "is_valid_json_array '[]'" is_valid_json_array '[]' "true"
test_case "is_empty_json_array '[]'" is_empty_json_array '[]' "true"
test_case "has_json_elements '[]'" has_json_elements '[]' "false"
echo ""

# Test 2: Empty array with whitespace
echo "Test 2: Empty array with whitespace"
EMPTY_WITH_WS='[
]'
test_case "is_valid_json_array (with whitespace)" is_valid_json_array "${EMPTY_WITH_WS}" "true"
test_case "is_empty_json_array (with whitespace)" is_empty_json_array "${EMPTY_WITH_WS}" "true"
test_case "has_json_elements (with whitespace)" has_json_elements "${EMPTY_WITH_WS}" "false"
echo ""

# Test 3: Empty array with extra whitespace and newlines
echo "Test 3: Empty array with extra whitespace"
EMPTY_WITH_MORE_WS='
[

]
'
test_case "is_valid_json_array (extra whitespace)" is_valid_json_array "${EMPTY_WITH_MORE_WS}" "true"
test_case "is_empty_json_array (extra whitespace)" is_empty_json_array "${EMPTY_WITH_MORE_WS}" "true"
test_case "has_json_elements (extra whitespace)" has_json_elements "${EMPTY_WITH_MORE_WS}" "false"
echo ""

# Test 4: Non-empty array (1 element)
echo "Test 4: Non-empty array (1 element)"
ONE_ELEMENT='[{"Id":1,"Name":"Test"}]'
test_case "is_valid_json_array (1 element)" is_valid_json_array "${ONE_ELEMENT}" "true"
test_case "is_empty_json_array (1 element)" is_empty_json_array "${ONE_ELEMENT}" "false"
test_case "has_json_elements (1 element)" has_json_elements "${ONE_ELEMENT}" "true"
echo ""

# Test 5: Non-empty array (multiple elements)
echo "Test 5: Non-empty array (multiple elements)"
MULTI_ELEMENT='[{"Id":1,"Name":"First"},{"Id":2,"Name":"Second"}]'
test_case "is_valid_json_array (multiple)" is_valid_json_array "${MULTI_ELEMENT}" "true"
test_case "is_empty_json_array (multiple)" is_empty_json_array "${MULTI_ELEMENT}" "false"
test_case "has_json_elements (multiple)" has_json_elements "${MULTI_ELEMENT}" "true"
echo ""

# Test 6: Invalid JSON
echo "Test 6: Invalid JSON"
INVALID_JSON='[invalid json'
test_case "is_valid_json_array (invalid JSON)" is_valid_json_array "${INVALID_JSON}" "false"
test_case "is_empty_json_array (invalid JSON)" is_empty_json_array "${INVALID_JSON}" "false"
test_case "has_json_elements (invalid JSON)" has_json_elements "${INVALID_JSON}" "false"
echo ""

# Test 7: Empty string
echo "Test 7: Empty string"
EMPTY_STRING=''
test_case "is_valid_json_array (empty string)" is_valid_json_array "${EMPTY_STRING}" "false"
test_case "is_empty_json_array (empty string)" is_empty_json_array "${EMPTY_STRING}" "false"
test_case "has_json_elements (empty string)" has_json_elements "${EMPTY_STRING}" "false"
echo ""

# Test 8: null
echo "Test 8: null"
NULL_VALUE='null'
test_case "is_valid_json_array (null)" is_valid_json_array "${NULL_VALUE}" "false"
test_case "is_empty_json_array (null)" is_empty_json_array "${NULL_VALUE}" "false"
test_case "has_json_elements (null)" has_json_elements "${NULL_VALUE}" "false"
echo ""

# Test 9: JSON object (not array)
echo "Test 9: JSON object (not array)"
JSON_OBJECT='{"Id":1,"Name":"Test"}'
test_case "is_valid_json_array (object)" is_valid_json_array "${JSON_OBJECT}" "false"
test_case "is_empty_json_array (object)" is_empty_json_array "${JSON_OBJECT}" "false"
test_case "has_json_elements (object)" has_json_elements "${JSON_OBJECT}" "false"
echo ""

# Test 10: ERROR string (from CLI failure)
echo "Test 10: ERROR string"
ERROR_STRING='ERROR'
test_case "is_valid_json_array (ERROR)" is_valid_json_array "${ERROR_STRING}" "false"
test_case "is_empty_json_array (ERROR)" is_empty_json_array "${ERROR_STRING}" "false"
test_case "has_json_elements (ERROR)" has_json_elements "${ERROR_STRING}" "false"
echo ""

# Test 11: JSON string (not array)
echo "Test 11: JSON string"
JSON_STRING='"some string"'
test_case "is_valid_json_array (string)" is_valid_json_array "${JSON_STRING}" "false"
test_case "is_empty_json_array (string)" is_empty_json_array "${JSON_STRING}" "false"
test_case "has_json_elements (string)" has_json_elements "${JSON_STRING}" "false"
echo ""

# Test 12: JSON number (not array)
echo "Test 12: JSON number"
JSON_NUMBER='42'
test_case "is_valid_json_array (number)" is_valid_json_array "${JSON_NUMBER}" "false"
test_case "is_empty_json_array (number)" is_empty_json_array "${JSON_NUMBER}" "false"
test_case "has_json_elements (number)" has_json_elements "${JSON_NUMBER}" "false"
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
