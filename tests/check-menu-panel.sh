#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

source scripts/swift-sources.sh
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-menu-panel-tests.XXXXXX")
trap 'rm -f -- "$test_dir/menu-panel-tests"; rmdir "$test_dir"' EXIT

swiftc -parse-as-library "${panel_sources[@]}" tests/menu-panel-tests.swift \
    -o "$test_dir/menu-panel-tests"
"$test_dir/menu-panel-tests"
