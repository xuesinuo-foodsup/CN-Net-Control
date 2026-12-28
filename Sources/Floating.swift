import AppKit
import SwiftUI

/// 半透明悬浮窗：浮在所有 App 上方，切换桌面和全屏时也在，点它不会抢走当前 App 的焦点
@MainActor final class Floating: ObservableObject {
    static let shared = Floating()
    @Published private(set) var on = false
    private(set) var panel: NSPanel?
    private static let key = "floatingTopLeft"
    /// 测试实例不读写位置，以免影响正在使用的 App
    private let remember = ProcessInfo.processInfo.environment["PROXYMONITOR_HOME"] == nil

    /// 进入悬浮窗状态：显示悬浮窗，收起主窗口
    func enter() {
        let p = panel ?? make(); panel = p
        p.orderFrontRegardless(); on = true
        NSApp.windows.filter { $0.canBecomeMain }.forEach { $0.close() }
    }
    func close() {
        guard let p = panel else { return }
        savePosition(); p.orderOut(nil); on = false
    }
    func backToMain() { close(); Notifier.shared.openMain?() }

    func savePosition() {
        guard remember, let f = panel?.frame else { return }
        UserDefaults.standard.set([f.minX, f.maxY], forKey: Self.key)
    }

    private func make() -> NSPanel {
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
        if remember, let s = UserDefaults.standard.array(forKey: Self.key) as? [Double], s.count == 2,
           NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: s[0] + 40, y: s[1] - 20)) }) { o = NSPoint(x: s[0], y: s[1]) }
        p.setFrameTopLeftPoint(o)
        return p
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
    @State private var grab: (mouse: NSPoint, origin: NSPoint)?

    var body: some View {
        let node = m.shownNode(net.v2rayN?.currentKey), v6 = net.ipv6Check
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ForEach(Check.all(m, net, node), id: \.title) { c in
                    HStack(spacing: 4) {
                        Circle().fill(Color(nsColor: c.check.light.color)).frame(width: 7, height: 7)
                        Text(c.title)
                    }.help(c.check.detail).accessibilityElement(children: .ignore).accessibilityLabel("\(c.title)：\(c.check.detail)")
                }
                Spacer(minLength: 0)
                button("macwindow", "返回主窗口") { Floating.shared.backToMain() }
                button("xmark", "关闭悬浮窗") { Floating.shared.close() }
            }.font(.system(size: 11, weight: .medium))
            if v6.light == .red {
                Text(v6.detail).font(.system(size: 10)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let n = node {
                HStack(spacing: 5) {
                    Text(n.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    if net.isCurrent(n) { Text("当前").font(.system(size: 9)).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    if let e = m.latest(n.id)?.error, !e.isEmpty { Text(e).font(.system(size: 9)).foregroundStyle(.red).lineLimit(1) }
                }
                NodeCharts(m: m, node: n, compact: true)
            } else { Text("没有正在监控的线路").font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(width: Self.width, alignment: .leading)
        .background(Blur().opacity(0.9))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { _ in
            // 按鼠标在屏幕上的位移来移动；用手势自带的坐标会随窗口一起动，产生抖动
            guard let p = Floating.shared.panel else { return }
            let now = NSEvent.mouseLocation
            if grab == nil { grab = (now, p.frame.origin) }
            if let g = grab { p.setFrameOrigin(NSPoint(x: g.origin.x + now.x - g.mouse.x, y: g.origin.y + now.y - g.mouse.y)) }
        }.onEnded { _ in grab = nil; Floating.shared.savePosition() })
    }

    private func button(_ image: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: image).font(.system(size: 10, weight: .semibold)).frame(width: 16, height: 16).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
    }
}
