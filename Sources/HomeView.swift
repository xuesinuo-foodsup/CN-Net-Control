import SwiftUI
import AppKit

struct HomeView: View {
    @ObservedObject var m: Monitor
    @ObservedObject var net = NetStatus.shared
    let openMonitor: () -> Void
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.v6Key) private var showV6 = true

    var body: some View {
        let node = m.shownNode(net.v2rayN?.currentKey)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("检测").font(.headline)
                        Spacer()
                        if let t = net.updated { Text("IPv6 检查于 " + t.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                    }
                    HStack(alignment: .top, spacing: 24) {
                        check("IPv6设置", net.ipv6Check)
                        check("代理延迟", .delay(node.flatMap { m.latest($0.id) }))
                        check("线路良率", m.linesCheck)
                    }
                }.card()
                line(node)
                network
                HStack(spacing: 16) {
                    Text("状态栏显示").foregroundStyle(.secondary)
                    Toggle("延迟", isOn: $showDelay)
                    Toggle("下载速度", isOn: $showSpeed)
                    Toggle("IPv6设置", isOn: $showV6)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func check(_ title: String, _ c: Check) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(c.light.rawValue) \(title)").font(.title3.weight(.medium))
            Text(c.detail).font(.callout).foregroundStyle(c.light == .red ? Color.red : Color.secondary)
                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func line(_ node: Node?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let n = node {
                HStack(spacing: 8) {
                    Text(n.name).font(.headline)
                    if net.isCurrent(n) { CurrentTag() }
                    NodeStatus(m: m, node: n)
                    Spacer()
                    if net.v2rayN?.currentKey != nil, !net.isCurrent(n) {
                        Text("v2rayN 当前线路不在监控中，显示第一条")
                            .font(.caption).foregroundStyle(.secondary)
                    }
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

    /// 状态栏文字：各项不加前缀，用竖线分隔。status 为 nil 表示没有监控中的线路或还没有结果
    static func title(status: String?, delay: Double?, mbps: Double?, v6: Light, showDelay: Bool, showSpeed: Bool, showV6: Bool) -> String {
        var p: [String] = []
        if showDelay { p.append(status == "fail" ? "断连" : status == "local_down" ? "断网" : delay.map { String(format: "%.0fms", $0) } ?? "–ms") }
        if showSpeed { p.append((mbps.map { String(format: $0 < 10 ? "%.1f" : "%.0f", $0) } ?? "–") + "Mbps") }
        if showV6 { p.append(v6.rawValue) }
        return p.joined(separator: " | ")
    }
}

struct MenuBarLabel: View {
    @ObservedObject var m = Monitor.shared
    @ObservedObject var net = NetStatus.shared
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.v6Key) private var showV6 = true
    var body: some View {
        let n = m.shownNode(net.v2rayN?.currentKey), last = n.flatMap { m.latest($0.id) }
        let t = MenuBar.title(status: last?.status, delay: last?.delayMs, mbps: n.flatMap { m.speeds[$0.id]?.last?.mbps },
                              v6: net.ipv6Check.light, showDelay: showDelay, showSpeed: showSpeed, showV6: showV6)
        // 三项都不显示时留一个图标，否则状态栏里就找不到它了
        if t.isEmpty { Image(systemName: "network") } else { Text(t).monospacedDigit() }
    }
}

struct MenuBarMenu: View {
    @ObservedObject var m = Monitor.shared
    @ObservedObject var net = NetStatus.shared
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.v6Key) private var showV6 = true
    var body: some View {
        if let n = m.shownNode(net.v2rayN?.currentKey) { Text("线路：\(n.name)") }
        Text("\(net.ipv6Check.light.rawValue) IPv6设置：\(net.ipv6Check.detail)")
        Text("\(m.linesCheck.light.rawValue) 线路良率：\(m.linesCheck.detail)")
        Divider()
        Section("状态栏显示") {
            Toggle("延迟", isOn: $showDelay)
            Toggle("下载速度", isOn: $showSpeed)
            Toggle("IPv6设置", isOn: $showV6)
        }
        Divider()
        Button("打开主窗口") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("退出 CN Net Control") { NSApp.terminate(nil) }
    }
}
