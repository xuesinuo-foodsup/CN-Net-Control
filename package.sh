#!/bin/bash
# 把 build/ 里的 App 打成 dist/ 下的 DMG（Apple 芯片）
set -euo pipefail
cd "$(dirname "$0")"
S=$(mktemp -d); trap 'rm -rf "$S"' EXIT
ditto "build/VLESS Net Control.app" "$S/VLESS Net Control.app"; ln -s /Applications "$S/Applications"
mkdir -p dist; chmod 700 dist
V=$(plutil -extract CFBundleShortVersionString raw "build/VLESS Net Control.app/Contents/Info.plist")
OUT="dist/VLESS-Net-Control-$V-arm64.dmg"
hdiutil create -quiet -ov -volname "VLESS Net Control" -srcfolder "$S" -format UDZO "$OUT"
ls -lh dist
