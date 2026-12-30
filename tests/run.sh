#!/bin/bash
# tests/run.sh          全部测试：需要先在 App 里有两个节点，会真实联网
# XRAY=路径 tests/run.sh  换一个 Xray 核心跑，用来确认新旧版本都能用
# tests/run.sh offline  只跑离线部分：用虚构节点，不联网，不需要 Xray、v2rayN 和本机节点
set -uo pipefail
cd "$(dirname "$0")/.."
umask 077; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
SRC="$HOME/Library/Application Support/ProxyMonitor/nodes.json"
OFF="fresh logic alert rename"; [ "${1:-}" = offline ] && MODE=offline || MODE=all
# 开头就复制一份，测试途中在 App 里增删线路不影响结果
if [ $MODE = all ]; then
  cp "$SRC" "$W/nodes.json" && SRC="$W/nodes.json"
  python3 -I -c 'import json,sys;sys.exit(len(json.load(open(sys.argv[1])))<2)' "$SRC" || { echo "需要先在 App 里有至少两个节点"; exit 1; }
fi
[ $MODE = offline ] || cp "${XRAY:-$HOME/Library/Application Support/v2rayN/bin/xray/xray}" "$W/testcore"
sed -e 's/^@main$//' -e 's/private func tick/func tick/' Sources/App.swift > "$W/App.swift"
swiftc -swift-version 5 Sources/Core.swift Sources/Stats.swift tests/main.swift -o "$W/unit" & A=$!
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 Sources/Core.swift Sources/Stats.swift Sources/StatsView.swift Sources/NetInfo.swift Sources/V2rayN.swift Sources/HomeView.swift Sources/LoginItem.swift Sources/Notify.swift Sources/Windows.swift Sources/Update.swift Sources/Charts.swift Sources/SettingsView.swift "$W/App.swift" tests/monitor.swift -o "$W/mon" & B=$!
wait $A && wait $B || { echo "编译失败"; exit 1; }
run() {
  local src="$SRC"; case " $OFF " in *" $1 "*) src=tests/nodes.json;; esac
  local h="$W/$1" s="$W/$1/Library/Application Support/ProxyMonitor"; mkdir -p "$s"; python3 -I -c 'import json,sys;json.dump(json.load(open(sys.argv[1]))[:2],open(sys.argv[2],"w"))' "$src" "$s/nodes.json"
  [ "$1" = fresh ] && rm "$s/nodes.json"
  PROXYMONITOR_HOME="$h" "$W/mon" "$W/testcore" "$1" > "$W/$1.out" 2>&1; echo "退出码 $?" >> "$W/$1.out"
}
unit() { "$W/unit" "$@" > "$W/unit.out" 2>&1; echo "退出码 $?" >> "$W/unit.out"; }
if [ $MODE = offline ]; then L="$OFF"; unit
else L="$OFF link minute float restore home v2rayn caffeinate missing orphan toggle localdrop cadence"; unit "$W/testcore" "$SRC"; fi
P=(); for n in $L; do run "$n" & P+=($!); done; wait "${P[@]}"
for n in unit $L; do echo "== $n"; cat "$W/$n.out"; done | tee "$W/all" | grep -vE "PASS (Xray 接受|拒绝坏链接)"
if grep -qE "^FAIL|退出码 [1-9]" "$W/all"; then echo "有失败"; exit 1; else echo "全部通过：$(grep -c ^PASS "$W/all") 项"; fi
