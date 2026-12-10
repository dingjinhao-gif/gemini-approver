#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-log-tests.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT

swiftc -parse-as-library app-src/FileLog.swift tests/log-tests.swift -o "$test_dir/log-tests"
"$test_dir/log-tests"
