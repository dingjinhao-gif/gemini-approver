#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")"

build_dir=$(mktemp -d "$PWD/.gemini_v3-build.XXXXXX")
trap 'rm -rf -- "$build_dir"' EXIT
trap 'exit 1' HUP INT TERM
swiftc -O -parse-as-library -target "$(uname -m)-apple-macosx12.0" \
    app-src/ApproverCore.swift app-src/ProcessLease.swift app-src/WatcherSession.swift gemini_v3.swift -o "$build_dir/gemini_v3"
mv -f "$build_dir/gemini_v3" gemini_v3
echo "已编译 gemini_v3"
