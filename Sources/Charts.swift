import AppKit
import SwiftUI

/// 报告鼠标在视图里的横坐标，移开时为 nil。
/// 不用 SwiftUI 自带的悬停：悬浮窗不抢焦点，App 在后台时也要能响应。不接收点击，拖动窗口和右键菜单照常
struct HoverX: NSViewRepresentable {
    let report: (CGFloat?) -> Void
    final class Tracker: NSView {
        var report: (CGFloat?) -> Void = { _ in }
        private var token: NSObjectProtocol?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
        override func mouseMoved(with e: NSEvent) { report(convert(e.locationInWindow, from: nil).x) }
        override func mouseExited(with e: NSEvent) { report(nil) }
        /// 窗口被收起时收不到移开事件，要自己清掉，免得再打开时还留着
        override func viewDidMoveToWindow() {
            if let token { NotificationCenter.default.removeObserver(token) }
            token = window.map { w in
                NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self, weak w] _ in
                    MainActor.assumeIsolated { if w?.occlusionState.contains(.visible) == false { self?.report(nil) } }
                }
            }
        }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }
    func makeNSView(context: Context) -> Tracker { let v = Tracker(); v.report = report; return v }
    func updateNSView(_ v: Tracker, context: Context) { v.report = report }
}

/// 把提示放在图的上方，水平跟着 x 走；不超出图的右边，太窄时向左伸出
private struct AboveAt: Layout {
    let x: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            s.place(at: CGPoint(x: b.minX + min(max(x - z.width / 2, 0), b.width - z.width), y: b.minY - z.height - 1), proposal: .unspecified)
        }
    }
}

/// 折线图，横轴是一段固定的时间，按测量时间定位；电脑睡眠、本机断网等测不了线路的时段留空
struct Spark: View {
    /// value 为空时，线路的问题画红色竖线；本机断网留空，与没有记录一样
    struct Point: Equatable {
        let time: Date; let value: Double?; var status = "ok"
        var isBad: Bool { value == nil && status != "local_down" }
    }
    struct Axis: Equatable {
        let start: Date, end: Date
        var span: TimeInterval { max(end.timeIntervalSince(start), 1) }
        /// 到现在为止的 24 小时
        static func last24h(_ now: Date = Date()) -> Axis { Axis(start: now.addingTimeInterval(-Monitor.span), end: now) }
        /// 今天 0 点到 24 点，过去的部分有折线，剩下的留空，看着像今天的进度条
        static func today(_ now: Date = Date()) -> Axis {
            let d = Calendar.current.startOfDay(for: now)
            return Axis(start: d, end: Calendar.current.date(byAdding: .day, value: 1, to: d)!)
        }
        /// 左右各留 1 点，边上的线不会被裁掉
        func x(_ t: Date, _ width: CGFloat) -> CGFloat { 1 + (width - 2) * CGFloat(t.timeIntervalSince(start) / span) }
        func time(_ x: CGFloat, _ width: CGFloat) -> Date { start.addingTimeInterval(min(max(Double((x - 1) / max(width - 2, 1)), 0), 1) * span) }
    }

    let points: [Point]; let axis: Axis; let color: Color; let height: CGFloat
    /// 相邻两次相隔超过这个时间就断开，不连成一条线；悬停时离最近的点超过它也算没有记录
    var gap: TimeInterval = 150
    /// 数值对应的高度，0 为底、1 为顶。不给时按最大值自动缩放
    var scale: ((Double) -> Double)?
    /// 在这个数值处画一条横虚线，要与 scale 一起用
    var guide: Double?
    var unit = ""
    /// 今天的图：上方加一行过去 7 天的分布，下方加时刻，已过去的时段加底色。横轴须为 today
    var risk: [RiskBin]?
    /// 悬停只显示时间，不吸附到某次测量
    var timeOnly = false
    @State private var hover: CGFloat?      // 鼠标所在的横坐标

    private var stripHeight: CGFloat { risk == nil ? 0 : height / 2 }
    private var top: CGFloat { risk == nil ? 0 : stripHeight + 3 }
    private var labelHeight: CGFloat { risk == nil ? 0 : 10 }

    /// 延迟的纵轴：80 ms 及以下在底端，250 ms（黄灯门槛）在正中，800 ms 及以上在顶端，上下两段各自均匀
    static func delayHeight(_ ms: Double) -> Double {
        let low = 80.0, mid = Check.slowMs, high = 800.0
        return ms <= mid ? max(ms - low, 0) / (mid - low) / 2 : min(0.5 + (ms - mid) / (high - mid) / 2, 1)
    }
    static func points(_ h: [Sample], _ value: KeyPath<Sample, Double?>, in a: Axis, where on: (Sample) -> Bool = { _ in true }) -> [Point] {
        h.compactMap { $0.time >= a.start && $0.time <= a.end && on($0) ? Point(time: $0.time, value: $0[keyPath: value], status: $0.status) : nil }
    }
    static func nearest(_ p: [Point], _ t: Date, within: TimeInterval) -> Point? {
        p.min { abs($0.time.timeIntervalSince(t)) < abs($1.time.timeIntervalSince(t)) }.flatMap { abs($0.time.timeIntervalSince(t)) <= within ? $0 : nil }
    }
    private static func clock(_ t: Date, _ now: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.isDate(t, inSameDayAs: now) ? "HH:mm" : "MM-dd HH:mm"
        return f.string(from: t)
    }
    /// 悬停提示：时间和数值，没有数值时说明原因。不是今天的带上日期
    static func label(_ p: Point, unit: String, now: Date = Date()) -> String {
        let v = p.value.map { String(format: unit == "ms" ? "%.0f " : "%.1f ", $0) + unit }
            ?? ["fail": "断连", "local_down": "本机断网", "app_error": "监控程序出错"][p.status] ?? "没测到"
        return clock(p.time, now) + "  " + v
    }
    /// 鼠标处的提示。timeOnly 只显示时间
    static func tip(_ points: [Point], at t: Date, gap: TimeInterval, unit: String, timeOnly: Bool, now: Date = Date()) -> String {
        if timeOnly { return clock(t, now) }
        return nearest(points, t, within: gap).map { label($0, unit: unit, now: now) } ?? clock(t, now) + (t > now ? "" : "  没有记录")
    }
    private func target(_ t: Date) -> Point? { !timeOnly ? Self.nearest(points, t, within: gap) : nil }

    /// 把竖线合并成互不重叠的矩形，半透明的颜色才不会越叠越深
    static func bars(_ xs: [CGFloat], minWidth: CGFloat = 1.5) -> [(x: CGFloat, width: CGFloat)] {
        var out: [(x: CGFloat, width: CGFloat)] = []
        for x in xs.sorted() {
            let a = x - minWidth / 2, b = x + minWidth / 2
            if let l = out.last, a <= l.x + l.width { out[out.count - 1].width = max(l.width, b - l.x) } else { out.append((a, minWidth)) }
        }
        return out
    }

    var body: some View {
        let now = Date()
        Canvas { ctx, size in
            let w = size.width, y0 = top, h = height
            let peak = max(points.compactMap(\.value).max() ?? 1, 0.001) * 1.1
            // 固定纵轴时上下各留 1 点，贴着顶端的线不会被裁掉一半
            func y(_ v: Double) -> CGFloat { y0 + (scale.map { 1 + (h - 2) * (1 - $0(v)) } ?? h * (1 - v / peak)) }
            if let risk { drawDay(ctx, w, y0, h, risk, now) }
            if let guide, scale != nil {   // 先画，压在折线下面
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y(guide))); $0.addLine(to: CGPoint(x: w, y: y(guide))) },
                           with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            let bad = points.filter(\.isBad).map { axis.x($0.time, w) }
            ctx.fill(Path { p in for b in Self.bars(bad) { p.addRect(CGRect(x: b.x, y: y0, width: b.width, height: h)) } }, with: .color(.red.opacity(0.4)))
            var p = Path(), last: Date?
            for q in points {
                guard let v = q.value else { last = nil; continue }
                let pt = CGPoint(x: axis.x(q.time, w), y: y(v))
                if let l = last, q.time.timeIntervalSince(l) <= gap { p.addLine(to: pt) } else { p.move(to: pt); p.addLine(to: CGPoint(x: pt.x + 0.5, y: pt.y)) }
                last = q.time
            }
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            if let hover {
                let t = axis.time(hover, w), q = target(t), x = axis.x(q?.time ?? t, w)
                ctx.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: y0 + h)), with: .color(.primary.opacity(0.5)))
                if let v = q?.value { ctx.fill(Path(ellipseIn: CGRect(x: x - 3, y: y(v) - 3, width: 6, height: 6)), with: .color(color)) }
            }
        }
        .frame(height: top + height + labelHeight)
        .overlay { HoverX { if hover != $0 { hover = $0 } } }
        .overlay {
            GeometryReader { g in
                if let hover {
                    let t = axis.time(hover, g.size.width)
                    AboveAt(x: axis.x(target(t)?.time ?? t, g.size.width)) {
                        Text(Self.tip(points, at: t, gap: gap, unit: unit, timeOnly: timeOnly)).font(.system(size: height < 30 ? 10 : 11, weight: .medium)).monospacedDigit().fixedSize()
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .windowBackgroundColor)))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.2)))
                    }
                }
            }.allowsHitTesting(false)
        }
    }

    /// 今天的图特有的部分：分布、进度底色、时刻
    private func drawDay(_ ctx: GraphicsContext, _ w: CGFloat, _ y0: CGFloat, _ h: CGFloat, _ risk: [RiskBin], _ now: Date) {
        let nowX = axis.x(min(now, axis.end), w), full = w - 2
        ctx.fill(Path(CGRect(x: 1, y: y0, width: full, height: h)), with: .color(.primary.opacity(0.05)))
        ctx.fill(Path(CGRect(x: 1, y: y0, width: max(nowX - 1, 0), height: h)), with: .color(color.opacity(0.12)))
        ctx.fill(Path(CGRect(x: 1, y: 0, width: full, height: stripHeight)), with: .color(.primary.opacity(0.05)))
        for hour in [6, 12, 18] {
            let x = 1 + full * CGFloat(hour) / 24
            ctx.fill(Path(CGRect(x: x - 0.25, y: 0, width: 0.5, height: y0 + h)), with: .color(.primary.opacity(0.25)))
        }
        let bw = full / CGFloat(risk.count)
        var red = Path(), orange = Path()
        for (i, b) in risk.enumerated() where b.tests > 0 {
            func tall(_ n: Int) -> CGFloat { n == 0 ? 0 : max(stripHeight * CGFloat(n) / CGFloat(b.tests), 1.5) }
            let x = 1 + bw * CGFloat(i), r = tall(b.down), o = min(tall(b.slow), stripHeight - r)
            if r > 0 { red.addRect(CGRect(x: x, y: stripHeight - r, width: bw, height: r)) }
            if o > 0 { orange.addRect(CGRect(x: x, y: stripHeight - r - o, width: bw, height: o)) }
        }
        ctx.fill(red, with: .color(.red)); ctx.fill(orange, with: .color(.orange))
        for hour in [0, 6, 12, 18, 24] {
            let t = ctx.resolve(Text(String(hour)).font(.system(size: 8)).foregroundStyle(.secondary))
            ctx.draw(t, at: CGPoint(x: 1 + full * CGFloat(hour) / 24, y: y0 + h + 1), anchor: hour == 0 ? .topLeading : hour == 24 ? .topTrailing : .top)
        }
    }
}

struct Metric<Chart: View>: View {
    let title: String, value: String, unit: String, detail: String, help: String
    @ViewBuilder let chart: Chart
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // 说明只挂在文字上：图上悬停时显示的是数值，两种提示不能叠在一起
            Text(title).font(.caption).foregroundStyle(.secondary).help(help)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }.help(help)
            chart
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().help(help)
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 两列按 4:1 分宽
struct FourToOne: Layout {
    let spacing: CGFloat
    private func widths(_ w: CGFloat) -> [CGFloat] { let u = max(w - spacing, 0) / 5; return [u * 4, u] }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 0)).width
        let h = zip(subviews, widths(w)).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: w, height: h)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX
        for (s, w) in zip(subviews, widths(b.width)) { s.place(at: CGPoint(x: x, y: b.minY), proposal: ProposedViewSize(width: w, height: b.height)); x += w + spacing }
    }
}

private let delayHelp = "\n纵轴：底端是 80 ms 及以下，顶端是 800 ms 及以上\n正中的虚线：250 ms，达到后亮黄灯\n红色竖线：线路断连或没测到；空白：本机断网、电脑睡眠或程序没开"
private func summary(_ v: [Double]) -> String {
    guard !v.isEmpty else { return "暂无数据" }
    return String(format: "平均 %.0f · 最低 %.0f · 最高 %.0f", v.reduce(0, +) / Double(v.count), v.min()!, v.max()!)
}
private func measuredAt(_ s: Sample?) -> String {
    s.map { $0.time.formatted(date: Calendar.current.isDateInToday($0.time) ? .omitted : .abbreviated, time: .shortened) + " 测" } ?? "暂无数据"
}

private let riskHelp = "\n上方一行：过去 7 天同一时刻，红色为断连、橙色为高延迟（250 ms 以上或没测到），越高越频繁"

/// 主窗口延迟图的样式，在设置页选
enum MainChart: String, CaseIterable {
    case day24 = "24h", today
    static let key = "mainChart"
    init(stored: String) { self = MainChart(rawValue: stored) ?? .day24 }
    var name: String { self == .day24 ? "最近 24 小时" : "今日 + 近 7 天分布" }
}

/// 主窗口的延迟和下载速度。延迟是最近 24 小时，或与悬浮窗相同的今日图；下载速度总是最近 24 小时。
/// 没开自动测速时只有延迟，铺满整行
struct NodeCharts: View {
    @ObservedObject var m: Monitor
    let node: Node
    @AppStorage(MainChart.key) private var style = MainChart.day24.rawValue
    var body: some View {
        let axis = Spark.Axis.last24h(), h = (m.history[node.id] ?? []).filter { $0.time >= axis.start }
        if m.autoSpeed { FourToOne(spacing: 24) { delay(axis, h); speed(axis, h) } } else { delay(axis, h) }
    }
    private func delay(_ last24h: Spark.Axis, _ all: [Sample]) -> some View {
        let today = MainChart(stored: style) == .today, axis = today ? Spark.Axis.today() : last24h
        let h = today ? all.filter { $0.time >= axis.start } : all
        let text = (today ? "今日 " : "近 24 小时 ") + summary(h.compactMap(\.delayMs))
        return Metric(title: "延迟", value: m.latest(node.id)?.delayMs.map { String(format: "%.0f", $0) } ?? "–", unit: "ms", detail: text, help: text + delayHelp + (today ? riskHelp : "")) {
            Spark(points: Spark.points(h, \.delayMs, in: axis), axis: axis, color: .blue, height: today ? 40 : 34, scale: Spark.delayHeight, guide: Check.slowMs, unit: "ms",
                  risk: today ? m.risks[node.serverKey] ?? RiskBin.empty : nil)
        }
    }
    private func speed(_ axis: Spark.Axis, _ h: [Sample]) -> some View {
        let sp = m.speeds[node.id]?.last
        return Metric(title: "下载速度", value: sp?.mbps.map { String(format: "%.1f", $0) } ?? "–", unit: "Mbps", detail: measuredAt(sp),
                      help: "近 24 小时 " + summary(h.compactMap(\.mbps)) + " · 最近一次 " + measuredAt(sp)) {
            // 每半小时才有一次，漏掉两三次仍连着
            Spark(points: Spark.points(h, \.mbps, in: axis, where: \.tested), axis: axis, color: .teal, height: 34, gap: 6000, unit: "Mbps")
        }
    }
}

/// 悬浮窗的线路：一行名称和数字，下面是今天 0 点到 24 点的延迟图，上方对齐过去 7 天的分布，用来估计接下来什么时候会断
struct TodayChart: View {
    @ObservedObject var m: Monitor
    let node: Node, current: Bool
    private func number(_ title: String, _ v: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(v).font(.system(size: 15, weight: .semibold)).monospacedDigit()
            Text(unit).font(.system(size: 9)).foregroundStyle(.secondary)
        }.fixedSize()
    }
    var body: some View {
        let axis = Spark.Axis.today(), h = (m.history[node.id] ?? []).filter { $0.time >= axis.start }
        let last = m.latest(node.id), sp = m.speeds[node.id]?.last
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(node.name).font(.system(size: 11, weight: .semibold)).help(node.name)
                    if current { Text("当前").font(.system(size: 9)).foregroundStyle(.secondary).fixedSize() }
                }.layoutPriority(1)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    number("延迟", last?.delayMs.map { String(format: "%.0f", $0) } ?? "–", "ms")
                    if m.autoSpeed { number("下载", sp?.mbps.map { String(format: $0 >= 10 ? "%.0f" : "%.1f", $0) } ?? "–", "Mbps").help("最近一次 " + measuredAt(sp)) }
                }.layoutPriority(2)
                    .help("今日 " + summary(h.compactMap(\.delayMs)) + delayHelp + riskHelp)
                Spacer(minLength: 0)
                if let e = last?.error, !e.isEmpty { Text(e).font(.system(size: 9)).help(e) }
            }
            Spark(points: Spark.points(h, \.delayMs, in: axis), axis: axis, color: .blue, height: 28, scale: Spark.delayHeight, guide: Check.slowMs, unit: "ms",
                  risk: m.risks[node.serverKey] ?? RiskBin.empty, timeOnly: true)
        }.lineLimit(1)
    }
}
