#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-lease-tests.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT
swiftc -parse-as-library app-src/ProcessLease.swift tests/process-lease-tests.swift \
    -o "$test_dir/lease-tests"
"$test_dir/lease-tests"
