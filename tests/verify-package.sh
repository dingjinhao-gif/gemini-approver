#!/bin/bash
set -euo pipefail

if (( $# < 1 || $# > 2 )); then
    echo "用法: $0 <应用名>-<版本号>.dmg [旧版.dmg]" >&2
    exit 2
fi

check_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-package-test.XXXXXX")
repo=$(cd -P "$(dirname "$0")/.." && pwd)
layout_dir="$repo/packaging/dmg"
mount_dir="$check_dir/mount"
mounted=false
previous="$check_dir/previous"
previous_mounted=false
cleanup() {
    if $previous_mounted; then
        hdiutil detach -quiet "$previous" || true
    fi
    if [[ -d "$previous" ]]; then rmdir "$previous" || true; fi
    if $mounted; then
        hdiutil detach -quiet "$mount_dir" || true
    fi
    rmdir "$mount_dir" "$check_dir" || true
}
trap cleanup EXIT
mkdir "$mount_dir"
bash "$repo/scripts/check-release.sh"
hdiutil verify -quiet "$1"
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
for guide in 使用说明.txt README.txt LICENSE; do
    cmp "$mount_dir/$guide" "$repo/$guide"
    test "$(GetFileInfo -aC "$mount_dir/$guide")" = 1
    xattr -p com.apple.ResourceFork "$mount_dir/$guide" >/dev/null
done
resources="$app/Contents/Resources"
test ! -e "$resources/BRIDGE.md"
test "$(plutil -extract CFBundleDevelopmentRegion raw "$plist")" = en
for locale in en zh-Hans; do
    local_dir="$repo/resources/$locale.lproj"
    packaged_dir="$resources/$locale.lproj"
    if [[ "$locale" == en ]]; then guide=BRIDGE.en.md; else guide=BRIDGE.md; fi
    cmp "$repo/$guide" "$packaged_dir/BRIDGE.md"
    diff -r -x BRIDGE.md "$local_dir" "$packaged_dir"
    plutil -lint "$packaged_dir/Localizable.strings"
    for table in "$packaged_dir"/*.stringsdict; do
        if [[ -f "$table" ]]; then plutil -lint "$table"; fi
    done
done
cmp "$layout_dir/finder-layout.DS_Store" "$mount_dir/.DS_Store"
cmp "$layout_dir/install.tiff" "$mount_dir/.background/install.tiff"
test "$(plutil -extract CFBundleName raw "$plist")" = "$expected_name"
test "$(plutil -extract CFBundleDisplayName raw "$plist")" = "$expected_name"
test "$(plutil -extract CFBundleExecutable raw "$plist")" = GeminiApprover
test "$(plutil -extract CFBundleIdentifier raw "$plist")" = com.dingjinhao.gemini-approver
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
test "$version" = "$(plutil -extract CFBundleVersion raw "$plist")"
test "$version" = "$(cat "$repo/VERSION")"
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
if [[ ${GEMINI_APPROVER_RELEASE_MODE:-} == developer-id ]]; then
    codesign --verify --strict "$1"
    xcrun stapler validate "$1"
    for item in "$1" "$app" "$app/Contents/MacOS/axtool"; do
        signature=$(codesign --display --verbose=4 "$item" 2>&1)
        grep -q '^Authority=Developer ID Application: ' <<<"$signature"
        grep -q '^Timestamp=' <<<"$signature"
        if [[ "$item" != "$1" ]]; then grep -q '(runtime)' <<<"$signature"; fi
    done
elif [[ ${GEMINI_APPROVER_RELEASE_MODE:-} == test ]]; then
    for item in "$app" "$app/Contents/MacOS/axtool"; do
        signature=$(codesign --display --verbose=4 "$item" 2>&1)
        grep -q '^Signature=adhoc' <<<"$signature"
    done
fi
echo "DMG包结构、Finder界面资源、内置协议、版本、签名和macOS部署目标检查通过"

# 仅复制已核对过的资源和包信息。使用独立标识，不启动DMG中的可执行文件。
(
    scratch=$(mktemp -d "$check_dir/languages.XXXXXX")
    scratch=$(cd -P "$scratch" && pwd)
    trap 'python3 -B -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$scratch"' EXIT
    contents="$scratch/Probe.app/Contents"
    export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp"
    mkdir -p "$HOME" "$TMPDIR" "$contents/MacOS"
    cp "$plist" "$contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "local.testing.$(uuidgen)" "$contents/Info.plist"
    plutil -replace CFBundleExecutable -string Probe "$contents/Info.plist"
    ditto "$resources" "$contents/Resources"
    diff -rq "$resources" "$contents/Resources"

    cd "$repo"
    source scripts/swift-sources.sh
    flags=(-parse-as-library -target "$(uname -m)-apple-macosx12.0" -module-cache-path "$scratch/modules")
    if swiftc --version 2>&1 | grep -Eq 'Swift version ([6-9]|[1-9][0-9]+)\.'; then
        flags+=(-swift-version 6)
    fi
    probe="$contents/MacOS/Probe"
    swiftc "${flags[@]}" "${localization_sources[@]}" tests/BundleLanguageTests.swift -o "$probe"
    cd "$scratch"
    for languages in '(en)' '(fr)' '(ja)' '(zh-Hant)'; do
        "$probe" -AppleLanguages "$languages" en
    done
    for languages in '(zh-Hans)' '(zh-CN)' '(de,zh-Hans,en)'; do
        "$probe" -AppleLanguages "$languages" zh-Hans
    done
    echo "7组包内语言选择、界面文案、单复数和协议检查通过"
)

if (( $# == 2 )); then
    mkdir "$previous"
    hdiutil verify -quiet "$2"
    hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$previous" "$2"
    previous_mounted=true
    bash "$repo/tests/install-tests.sh" "$app" "$previous/GeminiApprover.app"
else
    bash "$repo/tests/install-tests.sh" "$app"
fi
