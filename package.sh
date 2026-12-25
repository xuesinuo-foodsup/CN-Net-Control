#!/bin/bash
# 把 build/ 里的 App 打成 dist/ 下的 DMG（Apple 芯片）
set -euo pipefail
cd "$(dirname "$0")"
S=$(mktemp -d); trap 'rm -rf "$S"' EXIT
ditto "build/代理监控.app" "$S/代理监控.app"; ln -s /Applications "$S/Applications"
mkdir -p dist; chmod 700 dist
V=$(plutil -extract CFBundleShortVersionString raw "build/代理监控.app/Contents/Info.plist")
OUT="dist/代理监控-$V-arm64.dmg"
[ -f "build/代理监控.app/Contents/Resources/default-nodes.json" ] && OUT="dist/代理监控-$V-arm64-含节点.dmg"
hdiutil create -quiet -ov -volname 代理监控 -srcfolder "$S" -format UDZO "$OUT"
ls -lh dist
