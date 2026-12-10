#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-menu-panel-tests.XXXXXX")
trap 'rm -f -- "$test_dir/menu-panel-tests"; rmdir "$test_dir"' EXIT

swiftc -parse-as-library app-src/MenuBarPanel.swift tests/menu-panel-tests.swift \
    -o "$test_dir/menu-panel-tests"
"$test_dir/menu-panel-tests"
