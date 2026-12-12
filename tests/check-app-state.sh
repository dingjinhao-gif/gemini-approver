#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-app-tests.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT

# 使用Swift 6工具链时，同时验证严格并发检查。Swift 5沿用工具链的默认语言版本。
flags=(-parse-as-library -D APP_TESTING -target "$(uname -m)-apple-macosx12.0")
if swiftc --version 2>&1 | grep -Eq 'Swift version ([6-9]|[1-9][0-9]+)\.'; then
    flags+=(-swift-version 6)
fi
swiftc "${flags[@]}" \
    app-src/{ApproverCore,ProcessLease,BridgeWatcher,FileLog,AppState,MenuBarPanel,MainWindowPlacement,GeminiApprover}.swift \
    tests/AppStateTests.swift -o "$test_dir/app-tests"
"$test_dir/app-tests"
