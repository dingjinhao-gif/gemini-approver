#!/bin/bash
# 重新打包 dmg（先执行 xcodebuild 不需要，直接编译 swift 源码）
set -e
cd "$(dirname "$0")"
APP_NAME=GeminiApprover
VERSION=1.5.1
APP="$HOME/Applications/$APP_NAME.app"
DMG="$APP_NAME-$VERSION.dmg"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
app_sources=()
for source in app-src/*.swift; do
    [[ "$source" == app-src/axtool.swift ]] || app_sources+=("$source")
done
swiftc -O -parse-as-library "${app_sources[@]}" -o "$APP/Contents/MacOS/$APP_NAME"
swiftc -O app-src/axtool.swift -o bin/axtool || echo "axtool build failed"
cp app-src/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>com.dingjinhao.gemini-approver</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
codesign --force --sign "GeminiApprover Code Signing" "$APP"
rm -rf /tmp/approver_dmg && mkdir -p /tmp/approver_dmg
cp -R "$APP" /tmp/approver_dmg/
ln -s /Applications /tmp/approver_dmg/Applications
cp 使用说明.txt /tmp/approver_dmg/ 2>/dev/null || true
hdiutil create -volname "$APP_NAME" -srcfolder /tmp/approver_dmg -ov -format UDZO "$DMG"
echo "dmg built: $(pwd)/$DMG"
