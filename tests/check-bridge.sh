#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-bridge-tests.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT

swiftc -parse-as-library app-src/BridgeWatcher.swift tests/bridge-tests.swift -o "$test_dir/bridge-tests"
"$test_dir/bridge-tests"

awk '/^## 终端命令文件中继协议/{body=1} body' BRIDGE.md > "$test_dir/bridge-doc"
awk '
    /^## 终端命令文件中继协议/{body=1}
    body && /^"""/{exit}
    body{gsub(/\\"/, "\""); print}
' app-src/GeminiApprover.swift > "$test_dir/bridge-clipboard"
diff -u "$test_dir/bridge-doc" "$test_dir/bridge-clipboard"
