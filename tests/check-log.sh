#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

source scripts/swift-sources.sh
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-log-tests.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT

swiftc -parse-as-library "${log_sources[@]}" tests/log-tests.swift -o "$test_dir/log-tests"
"$test_dir/log-tests"
