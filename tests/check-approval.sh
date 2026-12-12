#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

source scripts/swift-sources.sh
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-approval-test.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT
swiftc -D LOCALIZATION_TESTING -parse-as-library "${approval_sources[@]}" tests/ApprovalTests.swift \
    -o "$test_dir/approval-tests"
GEMINI_TEST_LANGUAGE=zh-Hans "$test_dir/approval-tests"
GEMINI_TEST_LANGUAGE=en "$test_dir/approval-tests"
