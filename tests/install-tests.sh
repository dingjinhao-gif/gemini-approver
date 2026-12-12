#!/bin/bash
set -euo pipefail
repo=$(cd -P "$(dirname "$0")/.." && pwd)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-install-test.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT
app=$1
target="测试目录/GeminiApprover.app"

install_copy() {
    bash "$repo/install-app.sh" "$app" "$test_dir/测试目录"
}

expect_refusal() {
    if install_copy >"$test_dir/result" 2>&1; then
        echo "安装程序覆盖了不应替换的目标" >&2
        exit 1
    fi
    grep -q '安装失败' "$test_dir/result"
}

mkdir -p "$test_dir/$target"
touch "$test_dir/$target/keep"
expect_refusal
test -f "$test_dir/$target/keep"
mv "$test_dir/$target" "$test_dir/unrelated"
ln -s "$test_dir/unrelated" "$test_dir/$target"
expect_refusal
test -L "$test_dir/$target"
test -f "$test_dir/unrelated/keep"
unlink "$test_dir/$target"

install_copy
plist="$test_dir/$target/Contents/Info.plist"
if (( $# == 2 )); then
    prior=$(plutil -extract CFBundleShortVersionString raw "$2/Contents/Info.plist")
    current=$(plutil -extract CFBundleShortVersionString raw "$plist")
    python3 -B - "$prior" "$current" <<'CHECK'
import sys
if tuple(map(int,sys.argv[1].split("."))) >= tuple(map(int,sys.argv[2].split("."))):
    sys.exit("Expected an older GeminiApprover DMG")
CHECK
    mv "$test_dir/$target" "$test_dir/first-install.app"
    bash "$repo/install-app.sh" "$2" "$test_dir/测试目录"
    cmp "$plist" "$2/Contents/Info.plist"
else
    plutil -replace CFBundleShortVersionString -string 1.6.1 "$plist"
    codesign --force --sign - "$test_dir/$target"
fi
install_copy
cmp "$plist" "$app/Contents/Info.plist"
codesign --verify --deep --strict "$test_dir/$target"

plutil -replace CFBundleShortVersionString -string 99.0.0 "$plist"
codesign --force --sign - "$test_dir/$target"
expect_refusal
test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = 99.0.0
echo "临时目录首装、升级、拒绝降级及同名目录保护测试通过"
