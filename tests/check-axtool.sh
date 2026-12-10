#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-axtool-tests.XXXXXX")
trap 'rm -f -- "$test_dir/axtool-tests" "$test_dir/axtool" "$test_dir/stderr"; rmdir "$test_dir"' EXIT

swiftc -D AXTOOL_TESTING -parse-as-library app-src/axtool.swift tests/axtool-tests.swift \
    -o "$test_dir/axtool-tests"
"$test_dir/axtool-tests"

# 打包脚本直接编译此文件。用不存在的Bundle测试参数校验，无需启动实际应用。
swiftc -O app-src/axtool.swift -o "$test_dir/axtool"
status=0
"$test_dir/axtool" click --bundle invalid.example.axtool.test --match example --index -1 \
    2>"$test_dir/stderr" || status=$?
test "$status" = 2
grep -q -- '--index must be a nonnegative integer' "$test_dir/stderr"

# 对照仓库文档和App复制的axtool命令说明。
axtool_section() {
    awk '
        /^## UI 自动化扩展/{body=1}
        body && /^## / && !/^## UI 自动化扩展/{exit}
        body{print}
    ' "$1"
}
diff -u <(axtool_section BRIDGE.md) <(axtool_section app-src/GeminiApprover.swift)
