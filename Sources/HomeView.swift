import SwiftUI
import AppKit

struct HomeView: View {
    @ObservedObject var m: Monitor
    @ObservedObject var net = NetStatus.shared
    let openMonitor: () -> Void
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.v6Key) private var showV6 = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(m.normalCount) / \(m.active.count)").font(.system(size: 34, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(m.normalCount < m.measuredCount ? Color.red : Color.primary)
                    Text("Xray 链接正常 / 监控中").foregroundStyle(.secondary)
                }
                line
                network
                HStack(spacing: 16) {
                    Text("状态栏显示").foregroundStyle(.secondary)
                    Toggle("延迟", isOn: $showDelay)
                    Toggle("下载速度", isOn: $showSpeed)
                    Toggle("IPv6", isOn: $showV6)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var line: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let n = m.shownNode {
                HStack(spacing: 8) {
                    Picker("线路", selection: Binding(get: { n.id }, set: { m.shownID = $0 })) {
                        ForEach(m.active) { Text($0.name).tag($0.id) }
                    }.labelsHidden().fixedSize()
                    NodeStatus(m: m, node: n)
                    Spacer()
                }
                NodeMetrics(m: m, node: n)
            } else {
                HStack {
                    Text(m.nodes.isEmpty ? "还没有监控线路" : "没有正在监控的线路").foregroundStyle(.secondary)
                    Spacer()
                    Button(m.nodes.isEmpty ? "去添加" : "去开启", action: openMonitor)
                }
            }
        }.card()
    }

    private var network: some View {
        let i = net.info
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("当前网络").font(.headline)
                Text(i.iface.isEmpty ? "未联网" : "\(i.kind)（\(i.iface)）").foregroundStyle(.secondary)
                Spacer()
                if net.loading { ProgressView().controlSize(.small) }
                Button("刷新") { net.refresh() }.disabled(net.loading)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 8) {
                row("IPv6", i.ipv6 == .online ? "支持" : i.ipv6 == .addressOnly ? (net.loading ? "正在检测…" : "有地址，但连不上 IPv6 网络") : "不支持",
                    color: i.ipv6 == .online ? .green : .secondary)
                row("公网 IPv4", value(i.v4Public))
                row("本机 IPv4", i.v4Local.isEmpty ? "无" : i.v4Local)
                if i.ipv6 != .none {
                    row("公网 IPv6", value(i.v6Public))
                    row("本机 IPv6", i.v6Local)
                }
                row("网卡 MAC", i.mac.isEmpty ? "无" : i.mac)
                // Wi-Fi 开启“专用无线局域网地址”时，对外用的 MAC 与硬件不同
                if !i.hardwareMac.isEmpty, i.hardwareMac != i.mac { row("硬件 MAC", i.hardwareMac) }
            }
        }.card()
    }
    private func value(_ s: String) -> String { !s.isEmpty ? s : (net.loading || net.updated == nil ? "正在查询…" : "查询失败") }
    private func row(_ k: String, _ v: String, color: Color = .primary) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).foregroundStyle(color).monospacedDigit().textSelection(.enabled)
        }
    }
}

extension View {
    func card() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

// MARK: - 状态栏

enum MenuBar {
    static let delayKey = "menuDelay", speedKey = "menuSpeed", v6Key = "menuIPv6"

    /// 状态栏文字。status 为 nil 表示没有监控中的线路或还没有结果
    static func title(status: String?, delay: Double?, mbps: Double?, v6: NetInfo.V6,
                      showDelay: Bool, showSpeed: Bool, showV6: Bool) -> String {
        var p: [String] = []
        if showDelay { p.append(status == "fail" ? "断连" : status == "local_down" ? "断网" : delay.map { String(format: "%.0fms", $0) } ?? "–ms") }
        if showSpeed { p.append("↓" + (mbps.map { String(format: $0 < 10 ? "%.1f" : "%.0f", $0) } ?? "–") + "Mbps") }
        if showV6 { p.append(v6 == .online ? "IPv6 ✓" : "IPv6 ✗") }
        return p.joined(separator: " ")
    }
}

struct MenuBarLabel: View {
    @ObservedObject var m = Monitor.shared
    @ObservedObject var net = NetStatus.shared
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.v6Key) private var showV6 = false
    var body: some View {
        let n = m.shownNode, last = n.flatMap { m.history[$0.id]?.last }
        let t = MenuBar.title(status: last?.status, delay: last?.delayMs, mbps: n.flatMap { m.speeds[$0.id]?.last?.mbps },
                              v6: net.info.ipv6, showDelay: showDelay, showSpeed: showSpeed, showV6: showV6)
        // 三项都不显示时留一个图标，否则状态栏里就找不到它了
        if t.isEmpty { Image(systemName: "network") } else { Text(t).monospacedDigit() }
    }
}

struct MenuBarMenu: View {
    @ObservedObject var m = Monitor.shared
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.v6Key) private var showV6 = false
    var body: some View {
        Text("链接正常 \(m.normalCount) / 监控中 \(m.active.count)")
        if let n = m.shownNode {
            Picker("显示的线路", selection: Binding(get: { n.id }, set: { m.shownID = $0 })) {
                ForEach(m.active) { Text($0.name).tag($0.id) }
            }
        }
        Divider()
        Section("状态栏显示") {
            Toggle("延迟", isOn: $showDelay)
            Toggle("下载速度", isOn: $showSpeed)
            Toggle("是否有 IPv6", isOn: $showV6)
        }
        Divider()
        Button("打开主窗口") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("退出 CN Net Control") { NSApp.terminate(nil) }
    }
}
