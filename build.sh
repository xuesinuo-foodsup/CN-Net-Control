#!/bin/bash
# 编译并打包成 build/CN Net Control.app
set -euo pipefail
cd "$(dirname "$0")"
APP="build/CN Net Control.app"
mkdir -p build; chmod 700 build; rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 Sources/*.swift -o "$APP/Contents/MacOS/CNNetControl"
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<!-- 标识沿用旧名，升级后设置、节点和日志才能接上 -->
<key>CFBundleIdentifier</key><string>local.proxymonitor</string>
<key>CFBundleName</key><string>CN Net Control</string>
<key>CFBundleDisplayName</key><string>CN Net Control</string>
<key>CFBundleExecutable</key><string>CNNetControl</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.27</string>
<key>CFBundleVersion</key><string>30</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
xattr -cr "$APP"
codesign --force -s - "$APP"
echo "OK: $PWD/$APP"
