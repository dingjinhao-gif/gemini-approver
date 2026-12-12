#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

source scripts/swift-sources.sh
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-bridge-tests.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT

swiftc -D LOCALIZATION_TESTING -parse-as-library "${bridge_sources[@]}" tests/bridge-tests.swift -o "$test_dir/bridge-tests"
GEMINI_TEST_LANGUAGE=zh-Hans "$test_dir/bridge-tests"
GEMINI_TEST_LANGUAGE=en "$test_dir/bridge-tests" --localization-only
