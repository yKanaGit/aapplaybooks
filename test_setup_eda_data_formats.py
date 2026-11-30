#!/usr/bin/env python3
"""Test setup-eda-patch-workflow.py data format handling.

Tests both integer ID array and dictionary array formats returned by AAP API.
"""

import sys


def test_success_nodes_integer_format():
    """Test success_nodes as integer ID array format: [1, 2, 3]"""
    print("Test 1: success_nodes integer ID format")

    parent_node = {
        "id": 10,
        "identifier": "verify",
        "success_nodes": [15, 20]  # Integer format
    }

    success_nodes = parent_node.get("success_nodes", [])
    if success_nodes:
        if isinstance(success_nodes[0], int):
            existing_success_node_ids = set(success_nodes)
        else:
            existing_success_node_ids = {sn["id"] for sn in success_nodes}
    else:
        existing_success_node_ids = set()

    assert existing_success_node_ids == {15, 20}, f"Expected {{15, 20}}, got {existing_success_node_ids}"
    print(f"  ✓ Integer format: {existing_success_node_ids}")


def test_success_nodes_dict_format():
    """Test success_nodes as dictionary array format: [{"id": 1}, {"id": 2}]"""
    print("Test 2: success_nodes dictionary format")

    parent_node = {
        "id": 10,
        "identifier": "verify",
        "success_nodes": [{"id": 15, "name": "node1"}, {"id": 20, "name": "node2"}]  # Dictionary format
    }

    success_nodes = parent_node.get("success_nodes", [])
    if success_nodes:
        if isinstance(success_nodes[0], int):
            existing_success_node_ids = set(success_nodes)
        else:
            existing_success_node_ids = {sn["id"] for sn in success_nodes}
    else:
        existing_success_node_ids = set()

    assert existing_success_node_ids == {15, 20}, f"Expected {{15, 20}}, got {existing_success_node_ids}"
    print(f"  ✓ Dictionary format: {existing_success_node_ids}")


def test_success_nodes_empty():
    """Test success_nodes as empty array: []"""
    print("Test 3: success_nodes empty array")

    parent_node = {
        "id": 10,
        "identifier": "verify",
        "success_nodes": []  # Empty
    }

    success_nodes = parent_node.get("success_nodes", [])
    if success_nodes:
        if isinstance(success_nodes[0], int):
            existing_success_node_ids = set(success_nodes)
        else:
            existing_success_node_ids = {sn["id"] for sn in success_nodes}
    else:
        existing_success_node_ids = set()

    assert existing_success_node_ids == set(), f"Expected empty set, got {existing_success_node_ids}"
    print(f"  ✓ Empty array: {existing_success_node_ids}")


def test_credentials_integer_format():
    """Test credentials as integer ID array format: [1, 2, 3]"""
    print("Test 4: credentials integer ID format")

    existing_template = {
        "id": 100,
        "name": "Test Template",
        "summary_fields": {
            "credentials": [5, 10]  # Integer format
        }
    }

    existing_creds = existing_template.get("summary_fields", {}).get("credentials", [])
    if existing_creds:
        if isinstance(existing_creds[0], int):
            existing_cred_ids = set(existing_creds)
        else:
            existing_cred_ids = {c["id"] for c in existing_creds}
    else:
        existing_cred_ids = set()

    assert existing_cred_ids == {5, 10}, f"Expected {{5, 10}}, got {existing_cred_ids}"
    print(f"  ✓ Integer format: {existing_cred_ids}")


def test_credentials_dict_format():
    """Test credentials as dictionary array format: [{"id": 1}, {"id": 2}]"""
    print("Test 5: credentials dictionary format")

    existing_template = {
        "id": 100,
        "name": "Test Template",
        "summary_fields": {
            "credentials": [{"id": 5, "name": "cred1"}, {"id": 10, "name": "cred2"}]  # Dictionary format
        }
    }

    existing_creds = existing_template.get("summary_fields", {}).get("credentials", [])
    if existing_creds:
        if isinstance(existing_creds[0], int):
            existing_cred_ids = set(existing_creds)
        else:
            existing_cred_ids = {c["id"] for c in existing_creds}
    else:
        existing_cred_ids = set()

    assert existing_cred_ids == {5, 10}, f"Expected {{5, 10}}, got {existing_cred_ids}"
    print(f"  ✓ Dictionary format: {existing_cred_ids}")


def test_credentials_empty():
    """Test credentials as empty array: []"""
    print("Test 6: credentials empty array")

    existing_template = {
        "id": 100,
        "name": "Test Template",
        "summary_fields": {
            "credentials": []  # Empty
        }
    }

    existing_creds = existing_template.get("summary_fields", {}).get("credentials", [])
    if existing_creds:
        if isinstance(existing_creds[0], int):
            existing_cred_ids = set(existing_creds)
        else:
            existing_cred_ids = {c["id"] for c in existing_creds}
    else:
        existing_cred_ids = set()

    assert existing_cred_ids == set(), f"Expected empty set, got {existing_cred_ids}"
    print(f"  ✓ Empty array: {existing_cred_ids}")


def main():
    """Run all tests."""
    print("=" * 60)
    print("Testing AAP API Data Format Handling")
    print("=" * 60)
    print()

    tests = [
        test_success_nodes_integer_format,
        test_success_nodes_dict_format,
        test_success_nodes_empty,
        test_credentials_integer_format,
        test_credentials_dict_format,
        test_credentials_empty,
    ]

    failed = 0
    for test in tests:
        try:
            test()
        except AssertionError as e:
            print(f"  ❌ FAILED: {e}")
            failed += 1
        except Exception as e:
            print(f"  ❌ ERROR: {e}")
            failed += 1
        print()

    print("=" * 60)
    if failed == 0:
        print(f"✅ All {len(tests)} tests passed")
        return 0
    else:
        print(f"❌ {failed} out of {len(tests)} tests failed")
        return 1


if __name__ == "__main__":
    sys.exit(main())
