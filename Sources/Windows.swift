import AppKit
import SwiftUI

/// 管理主窗口和悬浮窗：同一时间只显示一个，并记住上次用的是哪个
@MainActor final class Windows: NSObject, NSWindowDelegate {
    static let shared = Windows()
    enum Style: String { case main, float }
    private(set) var panel: NSPanel?, window: NSWindow?
    private let store = Files.store

    /// 上次用的样式。关闭窗口和退出程序都不改变它
    private(set) var style: Style {
        get { store.string(forKey: "windowStyle").flatMap(Style.init) ?? .main }
        set { store.set(newValue.rawValue, forKey: "windowStyle") }
    }
    /// 退出时是否有窗口开着，只用来决定开机自启后要不要显示
    private var wasOpen: Bool {
        get { store.object(forKey: "windowOpen") as? Bool ?? true }
        set { store.set(newValue, forKey: "windowOpen") }
    }

    /// 打开上次的样式。启动程序、点程序坞、点通知都走这里
    func open() { show(style) }
    /// 开机自启：恢复关机前的样子，当时没开窗口就只留状态栏
    func openAtLogin() { if wasOpen { open() } }

    func show(_ s: Style) {
        switch s {
        case .float:
            let p = panel ?? makePanel(); panel = p
            p.orderFrontRegardless(); window?.close()
        case .main:
            let w = window ?? makeWindow(); window = w
            hidePanel()
            if w.isMiniaturized { w.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
        }
        style = s; wasOpen = true
    }
    /// 最小化到程序坞的主窗口算没有显示
    func isShown(_ s: Style) -> Bool {
        switch s { case .main: (window?.isVisible ?? false) && window?.isMiniaturized == false; case .float: panel?.isVisible ?? false }
    }
    /// 状态栏菜单用：显示着就隐藏，没显示就显示（同时收起另一个）
    func toggle(_ s: Style) {
        if !isShown(s) { return show(s) }
        switch s { case .main: window?.close(); case .float: closePanel() }
    }
    func closePanel() { hidePanel(); wasOpen = false }
    private func hidePanel() { if let p = panel, p.isVisible { savePosition(); p.orderOut(nil) } }
    /// 退出时系统也会关窗口，那不算用户关的
    var quitting = false
    func windowWillClose(_ n: Notification) { if !quitting { wasOpen = false } }

    func savePosition() {
        guard let f = panel?.frame else { return }
        store.set([f.minX, f.maxY], forKey: "floatingTopLeft")
    }

    private func makeWindow() -> NSWindow {
        let c = NSHostingController(rootView: ContentView())
        c.sizingOptions = .minSize; c.sceneBridgingOptions = .toolbars
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.contentViewController = c
        w.title = "CN Net Control"; w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false; w.isRestorable = false; w.delegate = self
        w.setContentSize(NSSize(width: 860, height: 720)); w.center()
        if !Files.testing { w.setFrameAutosaveName("main") }   // 自动保存只能写进正式设置
        return w
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: FloatingView.width, height: 120), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let c = NSHostingController(rootView: FloatingView()); c.sizingOptions = .preferredContentSize
        p.contentViewController = c
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.isExcludedFromWindowsMenu = true
        p.title = "CN Net Control 悬浮窗"
        p.layoutIfNeeded()
        // 默认在主屏右上角；上次的位置若已不在任何屏幕上（例如拔了外接屏）也回到默认
        let v = NSScreen.main?.visibleFrame ?? .zero
        var o = NSPoint(x: v.maxX - FloatingView.width - 16, y: v.maxY - 16)
        // 1.9 把位置存在同一个键里，升级后继续有效
        if let s = store.array(forKey: "floatingTopLeft") as? [Double], s.count == 2,
           NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: s[0] + 40, y: s[1] - 20)) }) { o = NSPoint(x: s[0], y: s[1]) }
        p.setFrameTopLeftPoint(o)
        return p
    }
}

/// 悬浮窗背景的透明度。只影响背景，文字、图表和状态底色不变淡
enum Clarity: Int, CaseIterable {
    case opaque = 1, low, medium, high, highest
    static let key = "floatClarity", standard = Clarity.medium
    /// 存的值不认识时用标准档
    init(stored: Int) { self = Clarity(rawValue: stored) ?? .standard }
    var name: String { ["不透明", "低", "中", "高", "最高"][rawValue - 1] }
    /// 毛玻璃的浓度。中档与 1.15 及以前相同；不透明档另加纯色底
    var blur: Double { [1, 1, 0.7, 0.4, 0.15][rawValue - 1] }
}

/// 悬浮窗右键菜单里的五档选择
struct ClarityPicker: View {
    @AppStorage(Clarity.key) private var level = Clarity.standard.rawValue
    var body: some View {
        Picker("悬浮窗透明度", selection: Binding(get: { Clarity(stored: level).rawValue }, set: { level = $0 })) {
            ForEach(Clarity.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
        }
    }
}

private struct Blur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active; return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct FloatingView: View {
    static let width: CGFloat = 340
    @ObservedObject var m = Monitor.shared
    @ObservedObject var net = NetStatus.shared
    @AppStorage(Clarity.key) private var level = Clarity.standard.rawValue
    @State private var grab: (mouse: NSPoint, origin: NSPoint)?

    var body: some View {
        let node = m.shownNode(net.v2rayN?.currentKey), v6 = net.ipv6Check, checks = Check.all(m, net, node)
        VStack(alignment: .leading, spacing: 6) {
            NoCoreBanner(compact: true)
            UpdateBanner(compact: true)
            HStack(spacing: 10) {
                ForEach(checks, id: \.title) { c in
                    HStack(spacing: 4) {
                        Circle().fill(Color(nsColor: c.check.light.color)).frame(width: 7, height: 7)
                        Text(c.short).lineLimit(1).fixedSize()
                    }.help(c.check.detail).accessibilityElement(children: .ignore).accessibilityLabel("\(c.title)：\(c.check.detail)")
                }
                Spacer(minLength: 0)
                Text(net.info.isp.isEmpty ? "–" : net.info.isp).foregroundStyle(.secondary).lineLimit(1)
                    .help("当前网络的运营商").accessibilityLabel("运营商：" + (net.info.isp.isEmpty ? "未知" : net.info.isp))
                button("macwindow", "返回主窗口") { Windows.shared.show(.main) }
                button("xmark", "关闭悬浮窗") { Windows.shared.closePanel() }
            }.font(.system(size: 11, weight: .medium))
            if v6.light == .red {
                Text(v6.detail).font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
            }
            if let n = node {
                HStack(spacing: 5) {
                    Text(n.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    if net.isCurrent(n) { Text("当前").font(.system(size: 9)).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    if let e = m.latest(n.id)?.error, !e.isEmpty { Text(e).font(.system(size: 9)).lineLimit(1) }
                }
                NodeCharts(m: m, node: n, compact: true)
            } else { Text("没有正在监控的线路").font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(width: Self.width, alignment: .leading)
        .background { ZStack {
            Blur().opacity(Clarity(stored: level).blur)
            if Clarity(stored: level) == .opaque { Color(nsColor: .windowBackgroundColor) }
            tint(Check.overall(checks.map(\.check.light)))
        } }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
        .contentShape(Rectangle())
        .contextMenu { ClarityPicker().pickerStyle(.inline) }
        .gesture(DragGesture(minimumDistance: 2).onChanged { _ in
            // 按鼠标在屏幕上的位移来移动；用手势自带的坐标会随窗口一起动，产生抖动
            guard let p = Windows.shared.panel else { return }
            let now = NSEvent.mouseLocation
            if grab == nil { grab = (now, p.frame.origin) }
            if let g = grab { p.setFrameOrigin(NSPoint(x: g.origin.x + now.x - g.mouse.x, y: g.origin.y + now.y - g.mouse.y)) }
        }.onEnded { _ in grab = nil; Windows.shared.savePosition() })
    }

    /// 底色表示整体状态，正常时无色
    @ViewBuilder private func tint(_ l: Light) -> some View {
        switch l { case .red: Color.red.opacity(0.4); case .yellow: Color.yellow.opacity(0.4); default: EmptyView() }
    }

    private func button(_ image: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: image).font(.system(size: 10, weight: .semibold)).frame(width: 16, height: 16).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
    }
}
