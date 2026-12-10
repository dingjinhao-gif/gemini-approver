#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-approval-test.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT
swiftc -parse-as-library app-src/ApproverCore.swift tests/ApprovalTests.swift \
    -o "$test_dir/approval-tests"
"$test_dir/approval-tests"
