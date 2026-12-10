#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."
test_dir=$(mktemp -d -t gemini-monitor-status)
trap 'rm -rf -- "$test_dir"' EXIT
swiftc -parse-as-library app-src/ApproverCore.swift app-src/MonitoringStatus.swift \
    tests/monitoring-status-tests.swift -o "$test_dir/monitoring-status-tests"
"$test_dir/monitoring-status-tests"
