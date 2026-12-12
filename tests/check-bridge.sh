#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-bridge-tests.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT

swiftc -parse-as-library app-src/BridgeWatcher.swift tests/bridge-tests.swift -o "$test_dir/bridge-tests"
"$test_dir/bridge-tests"
