#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."
bridge_sources=(app-src/BridgeWatcher.swift)

# 两个语言版本中的首条请求必须与可运行样本逐字相同。
for guide in BRIDGE.md BRIDGE.en.md; do
    if ! awk '/^```json$/ { show=1; next } show && /^```$/ { exit } show { print }' "$guide" |
        cmp -s examples/pwd.request.json -; then
        echo "Request example differs from $guide" >&2
        exit 1
    fi
done

umask 077
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-relay-example.XXXXXX")
cleanup() {
    if [[ -f "$build_dir/example" ]]; then unlink "$build_dir/example"; fi
    rmdir "$build_dir"
}
trap cleanup EXIT
swiftc -parse-as-library "${bridge_sources[@]}" examples/BridgeExample.swift -o "$build_dir/example"
# 只给示例传入运行需要的环境。测试进程会自己创建、清理临时队列。
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$build_dir" TMPDIR="$build_dir/" "$build_dir/example"
