#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-window-placement.XXXXXX")
trap 'rm -f -- "$test_dir/window-placement-tests"; rmdir "$test_dir"' EXIT

swiftc -parse-as-library app-src/MainWindowPlacement.swift tests/window-placement-tests.swift \
    -o "$test_dir/window-placement-tests"
"$test_dir/window-placement-tests"
