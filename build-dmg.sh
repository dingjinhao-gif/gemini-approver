#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")"

install_app=true
case "${1-}" in
    "") ;;
    --no-install) install_app=false ;;
    *) echo "用法: $0 [--no-install]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    echo "用法: $0 [--no-install]" >&2
    exit 2
fi

app_name=GeminiApprover
executable_name=GeminiApprover
version=1.6.1
min_macos=12.0
sign_identity=${GEMINI_APPROVER_SIGN_IDENTITY:-GeminiApprover Code Signing}
output_dir=${GEMINI_APPROVER_OUTPUT_DIR:-$PWD}
install_dir=${GEMINI_APPROVER_INSTALL_DIR:-$HOME/Applications}
dmg_name="$app_name-$version.dmg"
sdk=$(xcrun --sdk macosx --show-sdk-path)
architectures=(arm64 x86_64)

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
app_sources=()
for source in app-src/*.swift; do
    [[ "$source" == app-src/axtool.swift ]] || app_sources+=("$source")
done

for arch in "${architectures[@]}"; do
    target="$arch-apple-macosx$min_macos"
    swiftc -O -parse-as-library -sdk "$sdk" -target "$target" \
        "${app_sources[@]}" -o "$stage/$executable_name-$arch"
    swiftc -O -sdk "$sdk" -target "$target" \
        app-src/axtool.swift -o "$stage/axtool-$arch"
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

cp app-src/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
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
codesign --force --sign "$sign_identity" "$app/Contents/MacOS/axtool"
codesign --force --sign "$sign_identity" "$app"
codesign --verify --deep --strict "$app"

ln -s /Applications "$stage/image/Applications"
cp 使用说明.txt "$stage/image/"
swift packaging/dmg/set-guide-icon.swift "$stage/image/使用说明.txt"
mkdir "$stage/image/.background"
cp packaging/dmg/install.tiff "$stage/image/.background/"
cp packaging/dmg/finder-layout.DS_Store "$stage/image/.DS_Store"
hdiutil create -quiet -fs HFS+ -volname "$app_name" -srcfolder "$stage/image" \
    -format UDZO "$stage/$dmg_name"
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
    mkdir -p "$install_dir"
    /usr/bin/lockf -k "$install_dir/.$app_name.install.lock" /bin/bash -s -- \
        "$app" "$install_dir/$app_name.app" <<'INSTALL'
set -euo pipefail
source_app=$1
target_app=$2
install_stage=$(mktemp -d "$(dirname "$target_app")/.gemini-approver-install.XXXXXX")
trap 'rm -rf -- "$install_stage"' EXIT
trap 'exit 1' HUP INT TERM
ditto "$source_app" "$install_stage/new.app"
codesign --verify --deep --strict "$install_stage/new.app"
# 同卷原子替换。旧副本一直保留在目标路径，直到新副本准备好。
swift - "$install_stage/new.app" "$target_app" <<'SWIFT'
import Darwin

let source = CommandLine.arguments[1]
let target = CommandLine.arguments[2]
if renamex_np(source, target, UInt32(RENAME_EXCL)) != 0 {
    guard errno == EEXIST, renamex_np(source, target, UInt32(RENAME_SWAP)) == 0 else {
        perror("替换安装的App")
        exit(EXIT_FAILURE)
    }
}
SWIFT
echo "已安装 $target_app"
INSTALL
fi
