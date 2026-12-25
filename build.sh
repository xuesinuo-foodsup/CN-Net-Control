#!/bin/bash
# 用法：./build.sh [--with-nodes]   带参数时把本机当前的节点（含密钥）内置进 App，注意保管
# 编译并打包成 build/代理监控.app；Xray 核心从本机 v2rayN 复制一份放进 App
set -euo pipefail
cd "$(dirname "$0")"
CORE="${XRAY:-$HOME/Library/Application Support/v2rayN/bin/xray/xray}"
APP="build/代理监控.app"
mkdir -p build; chmod 700 build; rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 Sources/*.swift -o "$APP/Contents/MacOS/ProxyMonitor"
cp "$CORE" "$APP/Contents/Resources/proxymonitor-core"
chmod 755 "$APP/Contents/Resources/proxymonitor-core"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.proxymonitor</string>
<key>CFBundleName</key><string>代理监控</string>
<key>CFBundleDisplayName</key><string>代理监控</string>
<key>CFBundleExecutable</key><string>ProxyMonitor</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.3</string>
<key>CFBundleVersion</key><string>4</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
if [ "${1:-}" = "--with-nodes" ]; then
  python3 -I - "$HOME/Library/Application Support/ProxyMonitor/nodes.json" "$APP/Contents/Resources/default-nodes.json" <<'PY'
import json, sys
n = [{"name": x["name"], "link": x["link"]} for x in json.load(open(sys.argv[1]))]
assert n, "本机没有节点"
json.dump(n, open(sys.argv[2], "w"), ensure_ascii=False)
print("内置节点：", "、".join(x["name"] for x in n))
PY
fi
xattr -cr "$APP"
codesign --force -s - "$APP/Contents/Resources/proxymonitor-core"
codesign --force -s - "$APP"
echo "OK: $PWD/$APP"
