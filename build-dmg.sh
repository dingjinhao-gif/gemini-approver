#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")"

install_app=false
case "${1-}" in
    "") ;;
    --no-install) ;;
    --install) install_app=true ;;
    *) echo "用法: $0 [--install|--no-install]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    echo "用法: $0 [--install|--no-install]" >&2
    exit 2
fi

app_name=GeminiApprover
executable_name=GeminiApprover
source scripts/swift-sources.sh
bash scripts/check-release.sh
version=$(cat VERSION)
min_macos=12.0
sign_identity=${GEMINI_APPROVER_SIGN_IDENTITY:--}
output_dir=${GEMINI_APPROVER_OUTPUT_DIR:-$PWD}
install_dir=${GEMINI_APPROVER_INSTALL_DIR:-$HOME/Applications}
dmg_name="$app_name-$version.dmg"
sdk=$(xcrun --sdk macosx --show-sdk-path)
architectures=(arm64 x86_64)
if [[ "$sign_identity" == "-" ]]; then
    echo "使用临时签名，仅供本机开发与测试。重新构建后可能需要重新授权辅助功能。" >&2
fi

mkdir -p "$output_dir"
stage=$(mktemp -d "$output_dir/.gemini-approver-build.XXXXXX")
bin_stage=
cleanup() {
    if [[ -n "$bin_stage" ]]; then rm -rf -- "$bin_stage"; fi
    rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
app="$stage/image/$app_name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
for arch in "${architectures[@]}"; do
    target="$arch-apple-macosx$min_macos"
    swiftc -O -parse-as-library -sdk "$sdk" -target "$target" \
        "${app_sources[@]}" -o "$stage/$executable_name-$arch"
    swiftc -O -parse-as-library -sdk "$sdk" -target "$target" \
        "${ax_sources[@]}" -o "$stage/axtool-$arch"
done

for name in "$executable_name" axtool; do
    destination="$app/Contents/MacOS/$name"
    xcrun lipo -create "$stage/$name-arm64" "$stage/$name-x86_64" -output "$destination"
    built_archs=$(xcrun lipo -archs "$destination")
    for arch in "${architectures[@]}"; do
        if [[ " $built_archs " != *" $arch "* ]]; then
            echo "$name 缺少 $arch 架构" >&2
            exit 1
        fi
        actual_min=$(xcrun vtool -arch "$arch" -show-build "$destination" |
            awk '$1 == "minos" {print $2}')
        if [[ "$actual_min" != "${min_macos%.0}" && "$actual_min" != "$min_macos" ]]; then
            echo "$name ($arch) 的最低系统版本为 $actual_min，预期为 $min_macos" >&2
            exit 1
        fi
    done
done

for locale in en zh-Hans; do
    destination="$app/Contents/Resources/$locale.lproj"
    ditto "resources/$locale.lproj" "$destination"
    if [[ "$locale" == en ]]; then guide=BRIDGE.en.md; else guide=BRIDGE.md; fi
    cp "$guide" "$destination/BRIDGE.md"
done
cp app-src/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>$executable_name</string>
    <key>CFBundleIdentifier</key><string>com.dingjinhao.gemini-approver</string>
    <key>CFBundleName</key><string>$app_name</string>
    <key>CFBundleDisplayName</key><string>$app_name</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>$min_macos</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
sign_flags=(--force --sign "$sign_identity")
if [[ ${GEMINI_APPROVER_RELEASE_MODE:-test} == developer-id ]]; then
    [[ "$sign_identity" == "Developer ID Application: "* && -n ${GEMINI_APPROVER_KEYCHAIN:-} ]] || exit 1
    sign_flags+=(--keychain "$GEMINI_APPROVER_KEYCHAIN" --options runtime --timestamp)
fi
codesign "${sign_flags[@]}" "$app/Contents/MacOS/axtool"
codesign "${sign_flags[@]}" "$app"
codesign --verify --deep --strict "$app"

ln -s /Applications "$stage/image/Applications"
for guide in 使用说明.txt README.txt LICENSE; do
    cp "$guide" "$stage/image/"
    swift packaging/dmg/set-guide-icon.swift "$stage/image/$guide"
done
mkdir "$stage/image/.background"
cp packaging/dmg/install.tiff "$stage/image/.background/"
cp packaging/dmg/finder-layout.DS_Store "$stage/image/.DS_Store"
hdiutil create -quiet -fs HFS+ -volname "$app_name" -srcfolder "$stage/image" \
    -format UDZO "$stage/$dmg_name"
if [[ ${GEMINI_APPROVER_RELEASE_MODE:-test} == developer-id ]]; then
    codesign --force --timestamp --sign "$sign_identity" --keychain "$GEMINI_APPROVER_KEYCHAIN" "$stage/$dmg_name"
fi
hdiutil verify -quiet "$stage/$dmg_name"

mkdir -p bin
if [[ -d bin/axtool || -d "$output_dir/$dmg_name" ]]; then
    echo "预期的产物路径已被目录占用" >&2
    exit 1
fi
bin_stage=$(mktemp -d "bin/.axtool.XXXXXX")
cp -p "$app/Contents/MacOS/axtool" "$bin_stage/axtool"
mv -fh "$bin_stage/axtool" bin/axtool
mv -fh "$stage/$dmg_name" "$output_dir/$dmg_name"
echo "已生成 $output_dir/$dmg_name"

if $install_app; then
    bash install-app.sh "$app" "$install_dir"
fi
