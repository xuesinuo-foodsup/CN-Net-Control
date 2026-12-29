import SwiftUI
import AppKit
import Combine

struct HomeView: View {
    @ObservedObject var m: Monitor
    @ObservedObject var net = NetStatus.shared
    @ObservedObject private var updater = Updater.shared
    let openMonitor: () -> Void
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.ispKey) private var showISP = true
    @AppStorage(Clarity.key) private var clarity = Clarity.standard.rawValue

    var body: some View {
        let node = m.shownNode(net.v2rayN?.currentKey)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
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
                settings
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func check(_ title: String, _ c: Check) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(Color(nsColor: c.light.color)).frame(width: 10, height: 10)
                Text(title).font(.body.weight(.medium)).lineLimit(1)
            }
            Text(c.detail).font(.callout).foregroundStyle(c.light == .red ? Color.red : Color.secondary)
                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore).accessibilityLabel("\(title)：\(c.light.rawValue) \(c.detail)")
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
            // 与“检测”一样分栏铺满，每项上面是名称、下面是值
            HStack(alignment: .top, spacing: 12) {
                item("运营商", value(i.isp))
                item("公网 IPv4", value(i.v4Public))
                item("本机 IPv4", i.v4Local.isEmpty ? "无" : i.v4Local)
            }
            HStack(alignment: .top, spacing: 12) {
                item("IPv6", i.ipv6 == .online ? "支持" : i.ipv6 == .addressOnly ? (net.loading ? "正在检测…" : "有地址，但连不上") : "不支持",
                     color: i.ipv6 == .online ? .green : .primary)
                // Wi-Fi 开启“专用无线局域网地址”时，对外用的 MAC 与硬件不同
                item("网卡 MAC", i.mac.isEmpty ? "无" : i.mac)
                item("硬件 MAC", i.hardwareMac.isEmpty ? "无" : i.hardwareMac)
            }
            if i.ipv6 != .none {
                // IPv6 地址长，两栏才放得下
                HStack(alignment: .top, spacing: 12) {
                    item("公网 IPv6", value(i.v6Public))
                    item("本机 IPv6", i.v6Local)
                }
                item("IPv6 泄露实测", leak.0, color: leak.1)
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
    private func item(_ k: String, _ v: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(k).font(.callout).foregroundStyle(.secondary)
            Text(v).foregroundStyle(color).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).textSelection(.enabled).help(v)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 设置

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("设置").font(.headline)
                Spacer()
                LoginToggle().toggleStyle(.switch).controlSize(.small)
            }
            VStack(spacing: 8) {
                setting("状态栏数值") {
                    Chip(name: "延迟", on: showDelay) { showDelay.toggle() }
                    Chip(name: "下载速度", on: showSpeed) { showSpeed.toggle() }
                    Chip(name: "运营商", on: showISP) { showISP.toggle() }
                }
                setting("状态栏指示灯") { ForEach(MenuBar.lights, id: \.key) { LightChip(name: $0.name, key: $0.key) } }
                setting("悬浮窗透明度") {
                    ForEach(Clarity.allCases, id: \.rawValue) { c in Chip(name: c.name, on: Clarity(stored: clarity) == c) { clarity = c.rawValue } }
                }
                setting("版本") {
                    Text(Updater.current).monospacedDigit()
                    Text(updater.summary).foregroundStyle(updater.outcome == .failed && !updater.checking ? Color.red : Color.secondary).monospacedDigit().lineLimit(1)
                    Spacer(minLength: 0)
                    Button("检查更新") { Task { await updater.check() } }.disabled(updater.checking)
                }.frame(height: 26)
            }
        }.card()
    }
    /// 一行设置：左边是名称，右边的选项等宽铺满
    private func setting<C: View>(_ title: String, @ViewBuilder _ options: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
            options()
        }
    }
}

/// 设置里统一的选项按钮：选中为强调色，高度固定、宽度均分
private struct Chip: View {
    let name: String, on: Bool, act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(name).font(.callout.weight(on ? .medium : .regular)).lineLimit(1)
                .foregroundStyle(on ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 一个指示灯是否放进状态栏
private struct LightChip: View {
    let name: String
    @AppStorage private var on: Bool
    init(name: String, key: String) { self.name = name; _on = AppStorage(wrappedValue: MenuBar.defaultOn(key), key) }
    var body: some View { Chip(name: name, on: on) { on.toggle() } }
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
         ("代理延迟", "延迟", .delay(recent: node.map { m.recent($0.id) } ?? [])), ("线路良率", "良率", m.linesCheck)]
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
    struct Item: Equatable { var top = ""; var light: Light?; var unit: String; var highlight = false }

    /// status 为 nil 表示没有监控中的线路或还没有结果
    static func items(status: String?, delay: Double?, mbps: Double?, lights: [(name: String, light: Light)], isp: String, showDelay: Bool, showSpeed: Bool, showISP: Bool, update: Bool = false) -> [Item] {
        var p: [Item] = []
        if showDelay { p.append(Item(top: status == "fail" ? "断连" : status == "local_down" ? "断网" : delay.map { String(format: "%.0f", $0) } ?? "–", unit: "ms")) }
        if showSpeed { p.append(Item(top: mbps.map { String(format: $0 < 10 ? "%.1f" : "%.0f", $0) } ?? "–", unit: "Mbps")) }
        p += lights.map { Item(light: $0.light, unit: $0.name) }
        // 国外运营商的名字可能很长，状态栏放不下
        if showISP { p.append(Item(top: isp.isEmpty ? "–" : isp.count > 8 ? isp.prefix(7) + "…" : isp, unit: "运营商")) }
        if update { p.append(Item(top: "NEW", unit: "新版本", highlight: true)) }
        return p
    }

    /// 状态栏的文字不能分两行，所以画成图片。颜色在绘制时才取，会跟随状态栏深浅
    static func image(_ items: [Item]) -> NSImage {
        func text(_ s: String, _ size: CGFloat, _ w: NSFont.Weight, _ c: NSColor = .labelColor) -> NSAttributedString {
            NSAttributedString(string: s, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: w), .foregroundColor: c])
        }
        let cells = items.map { i in
            let t = text(i.top, 11, i.highlight ? .bold : .medium, i.highlight ? .systemOrange : .labelColor), u = text(i.unit, 8, .medium)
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

/// 状态栏图标，左键、右键都弹出菜单
@MainActor final class StatusBar: NSObject, NSMenuDelegate {
    static let shared = StatusBar()
    private(set) var item: NSStatusItem?
    private var shown: [MenuBar.Item]?, subs: Set<AnyCancellable> = []

    func start() {
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength); item = i
        let menu = NSMenu(); menu.delegate = self; i.menu = menu
        // 通知在值改变之前发出，合并后稍等再取
        Publishers.Merge4(Monitor.shared.objectWillChange.map { _ in }, NetStatus.shared.objectWillChange.map { _ in },
                          NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in },
                          Updater.shared.objectWillChange.map { _ in })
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
                              showDelay: on(MenuBar.delayKey), showSpeed: on(MenuBar.speedKey), showISP: on(MenuBar.ispKey), update: Updater.shared.latest != nil)
        guard t != shown else { return }
        shown = t
        // 全都不显示时留一个图标，否则状态栏里就找不到它了
        item?.button?.image = t.isEmpty ? NSImage(systemSymbolName: "network", accessibilityDescription: "CN Net Control") : MenuBar.image(t)
    }

    /// 每次弹出前按当前窗口状态重写菜单
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ t: String, _ a: Selector) { menu.addItem(withTitle: t, action: a, keyEquivalent: "").target = self }
        if let v = Updater.shared.latest {
            add("下载新版 \(v)", #selector(download)); menu.addItem(.separator())
        }
        add((Windows.shared.isShown(.float) ? "隐藏" : "显示") + "悬浮窗", #selector(float))
        add((Windows.shared.isShown(.main) ? "隐藏" : "显示") + "主窗口", #selector(main))
        menu.addItem(.separator())
        add("检查更新", #selector(checkUpdate))
        add("退出", #selector(quit))
    }
    @objc private func main() { Windows.shared.toggle(.main) }
    @objc private func float() { Windows.shared.toggle(.float) }
    @objc private func checkUpdate() { Updater.shared.checkAndTell() }
    @objc private func download() { Updater.shared.download() }
    @objc private func quit() { NSApp.terminate(nil) }
}
