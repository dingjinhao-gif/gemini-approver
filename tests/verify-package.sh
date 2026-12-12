#!/bin/bash
set -euo pipefail

if [[ $# != 1 ]]; then
    echo "用法: $0 <应用名>-<版本号>.dmg" >&2
    exit 2
fi

check_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-package-test.XXXXXX")
repo=$(cd -P "$(dirname "$0")/.." && pwd)
layout_dir="$repo/packaging/dmg"
mount_dir="$check_dir/mount"
mounted=false
cleanup() {
    if $mounted; then
        hdiutil detach -quiet "$mount_dir" || true
    fi
    rmdir "$mount_dir" "$check_dir" || true
}
trap cleanup EXIT
mkdir "$mount_dir"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount_dir" "$1"
mounted=true

image_name=$(basename "$1" .dmg)
expected_name=${image_name%-*}
test -n "$expected_name"
test "$expected_name" != "$image_name"
app="$mount_dir/$expected_name.app"
plist="$app/Contents/Info.plist"
test "$(diskutil info -plist "$mount_dir" | plutil -extract VolumeName raw -)" = "$expected_name"
test -L "$mount_dir/Applications"
test "$(readlink "$mount_dir/Applications")" = /Applications
test -s "$mount_dir/使用说明.txt"
cmp "$mount_dir/使用说明.txt" "$repo/使用说明.txt"
cmp "$app/Contents/Resources/BRIDGE.md" "$repo/BRIDGE.md"
test "$(GetFileInfo -aC "$mount_dir/使用说明.txt")" = 1
xattr -p com.apple.ResourceFork "$mount_dir/使用说明.txt" >/dev/null
cmp "$layout_dir/finder-layout.DS_Store" "$mount_dir/.DS_Store"
cmp "$layout_dir/install.tiff" "$mount_dir/.background/install.tiff"
test "$(plutil -extract CFBundleName raw "$plist")" = "$expected_name"
test "$(plutil -extract CFBundleDisplayName raw "$plist")" = "$expected_name"
test "$(plutil -extract CFBundleExecutable raw "$plist")" = GeminiApprover
test "$(plutil -extract CFBundleIdentifier raw "$plist")" = com.dingjinhao.gemini-approver
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
test "$version" = "$(plutil -extract CFBundleVersion raw "$plist")"
test "$version" = "$(sed -n 's/^version=//p' "$repo/build-dmg.sh")"
test "$image_name" = "$expected_name-$version"
test "$(plutil -extract LSMinimumSystemVersion raw "$plist")" = 12.0

for name in GeminiApprover axtool; do
    binary="$app/Contents/MacOS/$name"
    test -x "$binary"
    architectures=$(xcrun lipo -archs "$binary")
    for arch in arm64 x86_64; do
        [[ " $architectures " == *" $arch "* ]]
        version=$(xcrun vtool -arch "$arch" -show-build "$binary" | awk '$1 == "minos" {print $2}')
        [[ "$version" == 12 || "$version" == 12.0 ]]
    done
done

codesign --verify --deep --strict "$app"
echo "DMG包结构、Finder界面资源、内置协议、版本、签名和macOS部署目标检查通过"
bash "$repo/tests/install-tests.sh" "$app"
