#!/bin/bash
# 编译并打包成 build/CN Net Control.app（Apple 芯片和 Intel 通用）
set -euo pipefail
cd "$(dirname "$0")"
APP="build/CN Net Control.app"
mkdir -p build; chmod 700 build; rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# 两种芯片各编译一份，合成通用程序
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
P=()
for a in arm64 x86_64; do swiftc -O -swift-version 5 -parse-as-library -target $a-apple-macosx14.0 Sources/*.swift -o "$B/$a" & P+=($!); done
for p in "${P[@]}"; do wait "$p"; done
lipo -create "$B/arm64" "$B/x86_64" -output "$APP/Contents/MacOS/CNNetControl"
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
<key>CFBundleShortVersionString</key><string>1.31</string>
<key>CFBundleVersion</key><string>34</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
xattr -cr "$APP"
codesign --force -s - "$APP"
echo "OK: $PWD/$APP"
