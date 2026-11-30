#!/usr/bin/env python3
"""Test parse_tags() function with actual Lightspeed API tag format."""

import sys
sys.path.insert(0, '.')

from satellite_vulnerability import parse_tags

# Test 1: Actual Lightspeed API format
print("Test 1: Actual Lightspeed API format")
actual_tags = [
    {
        "key": "content_view",
        "namespace": "satellite",
        "value": "RHEL7-Patch-Demo"
    },
    {
        "key": "lifecycle_environment",
        "namespace": "satellite",
        "value": "RHEL7_QA"
    }
]

cv, le = parse_tags(actual_tags)
print(f"  Content View: {cv}")
print(f"  Lifecycle Environment: {le}")
assert cv == "RHEL7-Patch-Demo", f"Expected 'RHEL7-Patch-Demo', got '{cv}'"
assert le == "RHEL7_QA", f"Expected 'RHEL7_QA', got '{le}'"
print("  ✓ PASS")
print()

# Test 2: Legacy format (backward compatibility)
print("Test 2: Legacy format")
legacy_tags = [
    {
        "namespace": "content_view",
        "key": "name",
        "value": "RHEL7"
    },
    {
        "namespace": "lifecycle_environment",
        "key": "name",
        "value": "RHEL7_Dev"
    }
]

cv, le = parse_tags(legacy_tags)
print(f"  Content View: {cv}")
print(f"  Lifecycle Environment: {le}")
assert cv == "RHEL7", f"Expected 'RHEL7', got '{cv}'"
assert le == "RHEL7_Dev", f"Expected 'RHEL7_Dev', got '{le}'"
print("  ✓ PASS")
print()

# Test 3: Mixed format
print("Test 3: Mixed format")
mixed_tags = [
    {
        "key": "content_view",
        "namespace": "satellite",
        "value": "RHEL7-Patch-Demo"
    },
    {
        "namespace": "lifecycle_environment",
        "key": "name",
        "value": "RHEL7_Dev"
    }
]

cv, le = parse_tags(mixed_tags)
print(f"  Content View: {cv}")
print(f"  Lifecycle Environment: {le}")
assert cv == "RHEL7-Patch-Demo", f"Expected 'RHEL7-Patch-Demo', got '{cv}'"
assert le == "RHEL7_Dev", f"Expected 'RHEL7_Dev', got '{le}'"
print("  ✓ PASS")
print()

# Test 4: Empty tags
print("Test 4: Empty tags")
cv, le = parse_tags([])
print(f"  Content View: {cv}")
print(f"  Lifecycle Environment: {le}")
assert cv is None, f"Expected None, got '{cv}'"
assert le is None, f"Expected None, got '{le}'"
print("  ✓ PASS")
print()

# Test 5: None input
print("Test 5: None input")
cv, le = parse_tags(None)
print(f"  Content View: {cv}")
print(f"  Lifecycle Environment: {le}")
assert cv is None, f"Expected None, got '{cv}'"
assert le is None, f"Expected None, got '{le}'"
print("  ✓ PASS")
print()

print("All tests passed ✓")
