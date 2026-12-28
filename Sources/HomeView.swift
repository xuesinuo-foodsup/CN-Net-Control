import SwiftUI
import AppKit
import Combine

struct HomeView: View {
    @ObservedObject var m: Monitor
    @ObservedObject var net = NetStatus.shared
    let openMonitor: () -> Void
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.ispKey) private var showISP = true

    var body: some View {
        let node = m.shownNode(net.v2rayN?.currentKey)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("检测").font(.headline)
                        Spacer()
                        if let t = net.updated { Text("IPv6 检查于 " + t.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                        Button { Windows.shared.show(.float) } label: { Label("悬浮窗", systemImage: "pip.enter") }.help("收起主窗口，用半透明小窗浮在所有 App 上方")
                    }
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(Check.all(m, net, node), id: \.title) { check($0.title, $0.check) }
                    }
                }.card()
                line(node)
                network
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) {
                        Text("状态栏数值").foregroundStyle(.secondary)
                        Toggle("延迟", isOn: $showDelay)
                        Toggle("下载速度", isOn: $showSpeed)
                        Toggle("运营商", isOn: $showISP)
                        Spacer()
                        LoginToggle()
                    }
                    HStack(spacing: 16) {
                        Text("状态栏指示灯").foregroundStyle(.secondary)
                        ForEach(MenuBar.lights, id: \.key) { LightToggle(name: $0.name, key: $0.key) }
                    }
                    HStack(spacing: 16) {
                        Text("悬浮窗透明度").foregroundStyle(.secondary)
                        ClarityPicker().pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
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
                row("运营商", value(i.isp))
                row("IPv6", i.ipv6 == .online ? "支持" : i.ipv6 == .addressOnly ? (net.loading ? "正在检测…" : "有地址，但连不上 IPv6 网络") : "不支持",
                    color: i.ipv6 == .online ? .green : .secondary)
                row("公网 IPv4", value(i.v4Public))
                row("本机 IPv4", i.v4Local.isEmpty ? "无" : i.v4Local)
                if i.ipv6 != .none {
                    row("公网 IPv6", value(i.v6Public))
                    row("本机 IPv6", i.v6Local)
                    row("IPv6 泄露实测", leak.0, color: leak.1)
                }
                row("网卡 MAC", i.mac.isEmpty ? "无" : i.mac)
                // Wi-Fi 开启“专用无线局域网地址”时，对外用的 MAC 与硬件不同
                if !i.hardwareMac.isEmpty, i.hardwareMac != i.mac { row("硬件 MAC", i.hardwareMac) }
            }
        }.card()
    }
    private var leak: (String, Color) {
        switch net.info.leak {
        case .safe: return ("没有泄露", .green)
        case .leak: return ("泄露：不走 TUN，对方能看到本机真实 IPv6", .red)
        case .tunOff: return ("TUN 未开启，没有测", .secondary)
        case .unknown: return (net.loading ? "正在检测…" : "测不出结论", .secondary)
        }
    }
    private func value(_ s: String) -> String { !s.isEmpty ? s : (net.loading || net.updated == nil ? "正在查询…" : "查询失败") }
    private func row(_ k: String, _ v: String, color: Color = .primary) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).foregroundStyle(color).monospacedDigit().textSelection(.enabled)
        }
    }
}

/// 一个指示灯是否放进状态栏
private struct LightToggle: View {
    let name: String
    @AppStorage private var on: Bool
    init(name: String, key: String) { self.name = name; _on = AppStorage(wrappedValue: MenuBar.defaultOn(key), key) }
    var body: some View { Toggle(name, isOn: $on) }
}

extension View {
    func card() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

extension Check {
    /// 首页和悬浮窗展示的五项检测，short 是悬浮窗用的短名
    @MainActor static func all(_ m: Monitor, _ net: NetStatus, _ node: Node?) -> [(title: String, short: String, check: Check)] {
        [("Tun模式", "Tun", net.tunCheck), ("IPv6设置", "IPv6", net.ipv6Check), ("网络连接", "网络", net.networkCheck),
         ("代理延迟", "延迟", .delay(node.flatMap { m.latest($0.id) })), ("线路良率", "良率", m.linesCheck)]
    }
}

// MARK: - 状态栏

enum MenuBar {
    static let delayKey = "menuDelay", speedKey = "menuSpeed", v6Key = "menuIPv6", ispKey = "menuISP"
    /// 可放进状态栏的指示灯，名称和顺序与悬浮窗一致
    static let lights: [(name: String, key: String)] = [("Tun", "menuTun"), ("IPv6", v6Key), ("网络", "menuNetwork"), ("延迟", "menuDelayLight"), ("良率", "menuLines")]
    /// 后加的四个灯默认不显示，免得升级后状态栏突然变长
    static func defaultOn(_ key: String) -> Bool { ![lights[0].key, lights[2].key, lights[3].key, lights[4].key].contains(key) }

    /// 一项：上面是数值或圆点，下面是单位
    struct Item: Equatable { var top = ""; var light: Light?; var unit: String }

    /// status 为 nil 表示没有监控中的线路或还没有结果
    static func items(status: String?, delay: Double?, mbps: Double?, lights: [(name: String, light: Light)], isp: String, showDelay: Bool, showSpeed: Bool, showISP: Bool) -> [Item] {
        var p: [Item] = []
        if showDelay { p.append(Item(top: status == "fail" ? "断连" : status == "local_down" ? "断网" : delay.map { String(format: "%.0f", $0) } ?? "–", unit: "ms")) }
        if showSpeed { p.append(Item(top: mbps.map { String(format: $0 < 10 ? "%.1f" : "%.0f", $0) } ?? "–", unit: "Mbps")) }
        p += lights.map { Item(light: $0.light, unit: $0.name) }
        // 国外运营商的名字可能很长，状态栏放不下
        if showISP { p.append(Item(top: isp.isEmpty ? "–" : isp.count > 8 ? isp.prefix(7) + "…" : isp, unit: "运营商")) }
        return p
    }

    /// 状态栏的文字不能分两行，所以画成图片。颜色在绘制时才取，会跟随状态栏深浅
    static func image(_ items: [Item]) -> NSImage {
        func text(_ s: String, _ size: CGFloat, _ w: NSFont.Weight) -> NSAttributedString {
            NSAttributedString(string: s, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: w), .foregroundColor: NSColor.labelColor])
        }
        let cells = items.map { i in
            let t = text(i.top, 11, .medium), u = text(i.unit, 8, .medium)
            // 至少留三位数的宽度，数字变化时状态栏不会左右抖动
            return (i, t, u, ceil(max(t.size().width, u.size().width, i.light == nil ? text("000", 11, .medium).size().width : 0)))
        }
        let gap: CGFloat = 6, h: CGFloat = 22
        // 相邻的指示灯是一组，靠近些、不画分隔线
        func grouped(_ n: Int) -> Bool { n > 0 && items[n].light != nil && items[n - 1].light != nil }
        let width = cells.map(\.3).reduce(0, +) + items.indices.dropFirst().reduce(0) { $0 + (grouped($1) ? gap : gap * 2) }
        let img = NSImage(size: NSSize(width: width, height: h), flipped: false) { _ in
            var x: CGFloat = 0
            for (n, (i, t, u, w)) in cells.enumerated() {
                if n > 0 { x += grouped(n) ? gap : gap * 2 }
                if n > 0, !grouped(n) {
                    NSColor.labelColor.withAlphaComponent(0.35).setFill()
                    NSRect(x: x - gap - 0.5, y: 4, width: 1, height: 14).fill()
                }
                if let l = i.light {
                    l.color.setFill()
                    NSBezierPath(ovalIn: NSRect(x: x + w / 2 - 3.5, y: 11.5, width: 7, height: 7)).fill()
                } else { t.draw(at: NSPoint(x: x + (w - t.size().width) / 2, y: 9)) }
                u.draw(at: NSPoint(x: x + (w - u.size().width) / 2, y: 0.5))
                x += w
            }
            return true
        }
        img.accessibilityDescription = items.map { ($0.light?.rawValue ?? $0.top) + " " + $0.unit }.joined(separator: "，")
        return img
    }
}

extension Light {
    var color: NSColor {
        switch self { case .green: .systemGreen; case .yellow: .systemYellow; case .red: .systemRed; case .none: .systemGray }
    }
}

/// 状态栏图标：左键直接打开窗口，右键才有菜单
@MainActor final class StatusBar: NSObject {
    static let shared = StatusBar()
    private(set) var item: NSStatusItem?
    private var shown: [MenuBar.Item]?, subs: Set<AnyCancellable> = []

    func start() {
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength); item = i
        i.button?.target = self; i.button?.action = #selector(click)
        i.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // 通知在值改变之前发出，合并后稍等再取
        Publishers.Merge3(Monitor.shared.objectWillChange.map { _ in }, NetStatus.shared.objectWillChange.map { _ in },
                          NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in })
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.update() } }.store(in: &subs)
        update()
    }

    private func update() {
        let m = Monitor.shared, net = NetStatus.shared, d = UserDefaults.standard
        func on(_ k: String) -> Bool { d.object(forKey: k) as? Bool ?? MenuBar.defaultOn(k) }
        let n = m.shownNode(net.v2rayN?.currentKey), last = n.flatMap { m.latest($0.id) }
        let t = MenuBar.items(status: last?.status, delay: last?.delayMs, mbps: n.flatMap { m.speeds[$0.id]?.last?.mbps },
                              lights: zip(MenuBar.lights, Check.all(m, net, n)).filter { on($0.0.key) }.map { ($0.0.name, $0.1.check.light) }, isp: net.info.isp,
                              showDelay: on(MenuBar.delayKey), showSpeed: on(MenuBar.speedKey), showISP: on(MenuBar.ispKey))
        guard t != shown else { return }
        shown = t
        // 全都不显示时留一个图标，否则状态栏里就找不到它了
        item?.button?.image = t.isEmpty ? NSImage(systemSymbolName: "network", accessibilityDescription: "CN Net Control") : MenuBar.image(t)
    }

    @objc private func click() {
        let e = NSApp.currentEvent
        guard e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true, let b = item?.button else { return Windows.shared.open() }
        let menu = NSMenu()
        for (t, a) in [("打开主窗口", #selector(main)), ("打开悬浮窗", #selector(float)), ("", nil), ("退出 CN Net Control", #selector(quit))] as [(String, Selector?)] {
            if let a { menu.addItem(withTitle: t, action: a, keyEquivalent: "").target = self } else { menu.addItem(.separator()) }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 5), in: b)
    }
    @objc private func main() { Windows.shared.show(.main) }
    @objc private func float() { Windows.shared.show(.float) }
    @objc private func quit() { NSApp.terminate(nil) }
}
