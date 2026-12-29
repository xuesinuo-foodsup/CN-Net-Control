import SwiftUI
import AppKit

@MainActor
final class Monitor: ObservableObject {
    static let shared = Monitor()
    @Published var nodes: [Node] = []
    @Published var history: [UUID: [Sample]] = [:]
    @Published var speeds: [UUID: [Sample]] = [:]    // 只含测过速的轮次
    @Published var busy = false
    /// 提示 15 秒后自动消失；init 里设置的不触发 didSet，会一直显示
    @Published var notice = "" {
        didSet {
            noticeID += 1
            guard !notice.isEmpty else { return }
            let id = noticeID
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if let self, self.noticeID == id { self.notice = "" }
            }
        }
    }
    private var noticeID = 0
    @Published var nextRun: Date?
    @Published var sizeMB: Int { didSet { UserDefaults.standard.set(sizeMB, forKey: "sizeMB") } }
    /// 首页和状态栏展示的线路：v2rayN 当前使用的那条；它不在监控中时用第一条
    func shownNode(_ current: String?) -> Node? { active.first { current != nil && (try? VlessLink($0.link).key) == current } ?? active.first }
    /// 当前结果。太旧的不算，避免把上次运行留下的数据当成现状
    func latest(_ id: UUID) -> Sample? { history[id]?.last.flatMap { Date().timeIntervalSince($0.time) < 180 ? $0 : nil } }
    /// 延迟灯用的近 5 分钟结果，最后一条是当前结果；当前结果太旧时为空
    func recent(_ id: UUID) -> [Sample] {
        guard latest(id) != nil else { return [] }
        return (history[id] ?? []).suffix(20).filter { Date().timeIntervalSince($0.time) <= Check.delayWindow }
    }
    private func lastStatus(_ n: Node) -> String? { latest(n.id)?.status }
    var linesCheck: Check { .lines(active.map(lastStatus)) }
    private var cores: [UUID: XrayCore] = [:]
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var caffeinate: Process?
    private var round = 0
    private var sinceSpeed = Probe.speedEvery       // 距上次测速的有效轮数，首轮就测
    private var epoch: [UUID: Int] = [:]            // 每次开关加一，用来识别测量途中被开关过的节点
    private var canSave = true
    nonisolated static let keep = 240, keepSpeed = keep / Probe.speedEvery   // 约 4 小时

    init() {
        let s = UserDefaults.standard.integer(forKey: "sizeMB")
        sizeMB = s == 0 ? 5 : s
        signal(SIGPIPE, SIG_IGN)   // 核心意外退出时，写它的标准输入不应拖垮 App
        Files.prepare(); Files.reapOrphans()
        // 避免 App 在后台被系统降频，否则定时检查会被推迟；不影响 Mac 休眠
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "网络监控")
        do { nodes = try Files.loadNodes() }
        catch { canSave = false; notice = "节点文件读取失败，本次不会覆盖它：\(Files.nodes.path)" }
        // 打开程序时默认开启全部监控
        for i in nodes.indices { nodes[i].enabled = true }
        save()
        refreshActivity()
        Task { await restoreHistory(nodes) }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    /// 从日志恢复折线图，启动时和新加节点时用；删掉又加回来的节点由此接上以前的记录。读日志期间可能已有新结果，接在后面
    func restoreHistory(_ list: [Node]) async {
        let r = await bg { Files.recent(list, keep: Self.keep, keepSpeed: Self.keepSpeed) }
        func merge(_ old: [Sample], _ new: [Sample]?, _ keep: Int) -> [Sample] {
            let new = new ?? [], start = new.first?.time ?? .distantFuture
            return Array((old.filter { $0.time < start.addingTimeInterval(-1) } + new).suffix(keep))
        }
        for (id, v) in r where nodes.contains(where: { $0.id == id }) {
            if !v.all.isEmpty { history[id] = merge(v.all, history[id], Self.keep) }
            if !v.speed.isEmpty { speeds[id] = merge(v.speed, speeds[id], Self.keepSpeed) }
        }
    }

    var active: [Node] { nodes.filter(\.enabled) }
    var dailyGB: Double { Double(active.count * sizeMB) * 1440 / Double(Probe.speedEvery) / 1000 }

    func add(_ text: String) async -> Bool {
        let links = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for l in links {
            do {
                let v = try VlessLink(l)
                if has(v.key) { throw AppError("“\(v.name)” 已经在列表里") }
                try await Task.detached { try XrayCore.validate(l) }.value
                let name = uniqueName(v.name)
                let n = Node(name: name, link: l), twins = duplicates(of: n)
                nodes.append(n); save()
                await restoreHistory([n])
                notice = "已添加 \(name)" + (twins.isEmpty ? "" : "，它与“\(twins.map(\.name).joined(separator: "、"))”是同一个节点") + (v.ignored.isEmpty ? "" : "。链接里的 \(v.ignored.joined(separator: "、")) 参数暂不支持，已忽略，可能连不上")
            } catch { notice = error.localizedDescription; return false }
        }
        return !links.isEmpty
    }

    private func has(_ key: String) -> Bool { nodes.contains { (try? VlessLink($0.link).key) == key } }
    /// 列表里与它地址、端口都相同的其他节点
    func duplicates(of n: Node) -> [Node] { nodes.filter { $0.id != n.id && !n.server.isEmpty && $0.serverKey == n.serverKey } }
    private func uniqueName(_ base: String) -> String {
        var name = base, i = 2
        while nodes.contains(where: { $0.name == name }) { name = "\(base)-\(i)"; i += 1 }
        return name
    }

    /// 返回错误提示，成功时返回 nil
    func rename(_ id: UUID, to raw: String) -> String? {
        let name = raw.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard let i = nodes.firstIndex(where: { $0.id == id }) else { return nil }
        if name.isEmpty { return "名称不能为空" }
        if name == nodes[i].name { return nil }
        if nodes.contains(where: { $0.id != id && $0.name == name }) { return "“\(name)” 已被其他线路使用" }
        nodes[i].name = name
        save(); return nil
    }
    func move(_ id: UUID, to index: Int) {
        guard let i = nodes.firstIndex(where: { $0.id == id }), nodes.indices.contains(index), i != index else { return }
        nodes.insert(nodes.remove(at: i), at: index); save()
    }

    /// 导入 v2rayN 里有、这里没有的线路，并开始监控。除线路名外信息都相同的视为同一条
    func importV2rayN() async {
        do {
            let r = try await Task.detached { try V2rayN.lines() }.value
            var added: [UUID] = [], existed = 0, failed: [String] = []
            for l in r.lines {
                guard let v = try? VlessLink(l.link) else { failed.append(l.name); continue }
                if has(v.key) { existed += 1; continue }
                do { try await Task.detached { try XrayCore.validate(l.link) }.value } catch { failed.append(l.name); continue }
                let n = Node(name: uniqueName(v.name), link: l.link)
                nodes.append(n); added.append(n.id)
            }
            save()
            for id in added { set(id, true) }
            let new = nodes.filter { added.contains($0.id) }
            await restoreHistory(new)
            var t = ["导入 \(added.count) 条"]
            let twins = new.filter { !duplicates(of: $0).isEmpty }.count
            if twins > 0 { t.append("其中 \(twins) 条是重复节点，已标记") }
            if existed > 0 { t.append("跳过已有的 \(existed) 条") }
            if r.unsupported > 0 { t.append("\(r.unsupported) 条不是 VLESS，暂不支持") }
            if !failed.isEmpty { t.append("无法使用：" + failed.joined(separator: "、")) }
            notice = t.joined(separator: "，")
        } catch { notice = error.localizedDescription }
    }

    func set(_ id: UUID, _ on: Bool) {
        guard let i = nodes.firstIndex(where: { $0.id == id }) else { return }
        nodes[i].enabled = on
        epoch[id, default: 0] += 1
        if !on { stopCore(id) }
        nextRun = active.isEmpty ? nil : (on ? Date() : nextRun)
        save(); refreshActivity()
    }
    func setAll(_ on: Bool) { for n in nodes where n.enabled != on { set(n.id, on) } }
    func remove(_ id: UUID) {
        set(id, false); nodes.removeAll { $0.id == id }; history[id] = nil; speeds[id] = nil; save()
    }
    func shutdown() {
        XrayCore.stopAll()
        cores = [:]; stopCaffeinate()
    }

    private func save() {
        guard canSave else { return }
        do { try Files.saveNodes(nodes) } catch { notice = "保存节点失败：\(error.localizedDescription)" }
    }
    private func stopCore(_ id: UUID) { cores[id]?.stop(); cores[id] = nil }
    /// 有节点在监控时运行 caffeinate 防止 Mac 休眠（屏幕仍可熄灭），全部停止后关闭
    private func refreshActivity() {
        if active.isEmpty { stopCaffeinate() } else { startCaffeinate() }
        if nextRun == nil, !active.isEmpty { nextRun = Date() }
    }

    private func startCaffeinate() {
        guard caffeinate?.isRunning != true else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        // -i 防闲置休眠，-s 接电源时防系统休眠，-w 本 App 退出（含崩溃）时它自动结束
        p.arguments = ["-i", "-s", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        do { try p.run(); caffeinate = p } catch { notice = "caffeinate 启动失败，Mac 可能会休眠：\(error.localizedDescription)" }
    }
    private func stopCaffeinate() { if let p = caffeinate, p.isRunning { p.terminate() }; caffeinate = nil }

    private func tick() {
        guard !busy, let n = nextRun, Date() >= n, !active.isEmpty else { return }
        busy = true
        Task {
            refreshActivity()    // caffeinate 若被外部结束就重新拉起；若此刻已全部停止则不会启动
            await runRound()
            busy = false
            // 对齐到下一个整分钟
            nextRun = active.isEmpty ? nil : Date(timeIntervalSince1970: (floor(Date().timeIntervalSince1970 / 60) + 1) * 60)
        }
    }

    private func bg<T: Sendable>(_ f: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: f()) } }
    }

    private func runRound() async {
        let start = Date(), up = ProcessInfo.processInfo.systemUptime
        round += 1
        var list = active
        if round % 2 == 0 { list.reverse() }    // 轮换先后，避免总是同一个节点先测
        let size = sizeMB * 1_000_000
        let iface = Net.primaryInterface()
        var out: [UUID: Sample] = [:]
        let epochs = epoch
        func unchanged(_ id: UUID) -> Bool { epoch[id] == epochs[id] && nodes.contains { $0.id == id && $0.enabled } }

        let local: Double? = await bg {
            iface.flatMap { Net.localCheck($0) }
        }
        for n in list {
            let v = try? VlessLink(n.link)
            var s = Sample(); s.time = start; s.node = n.name; s.localMs = local; s.iface = iface ?? ""
            s.server = v.map { "\($0.host):\($0.port)" } ?? ""
            guard let iface else { s.status = "local_down"; s.error = "本机没有可用网络"; out[n.id] = s; continue }
            if let c = cores[n.id], !c.alive || c.interface != iface { stopCore(n.id) }
            if cores[n.id] == nil {
                let link = n.link
                switch await bg({ Result { try XrayCore(link: link, interface: iface) } }) {
                case .success(let c):
                    guard unchanged(n.id) else { c.stop(); continue }    // 启动期间被关掉了
                    cores[n.id] = c
                case .failure(let e): s.status = "app_error"; s.error = e.localizedDescription
                }
            }
            out[n.id] = s
        }
        // 延迟流量很小，各节点同时测；测速逐个进行，避免互相抢带宽
        await withTaskGroup(of: (UUID, Sample).self) { g in
            for n in list {
                guard let c = cores[n.id], let iface, let base = out[n.id], let v = try? VlessLink(n.link) else { continue }
                let port = c.port
                g.addTask { await self.bg {
                    var s = base
                    if let ip = Net.resolve(v.host, iface: iface) { s.ip = ip; s.tcpMs = Net.tcpPing(ip, v.port, iface: iface) }
                    Probe.delay(&s, port: port)
                    return (n.id, s)
                } }
            }
            for await (id, s) in g { out[id] = s }
        }
        // 有节点失败时再查一次本地网络，避免把测量途中的本机断网算到节点头上
        func recheckLocal() async {
            let bad = list.filter { ["fail", "partial"].contains(out[$0.id]?.status) }
            guard let iface, !bad.isEmpty else { return }
            if await bg({ Net.localCheck(iface) }) == nil {
                for n in bad { out[n.id]!.status = "local_down"; out[n.id]!.error += "；复查时本机断网" }
            }
        }
        await recheckLocal()
        let due = sinceSpeed >= Probe.speedEvery
        let speedNodes = list.filter { out[$0.id]?.status != "local_down" && Probe.needsSpeed(since: sinceSpeed, tested: speeds[$0.id] != nil) }
        for n in speedNodes {
            guard let c = cores[n.id], let base = out[n.id] else { continue }
            let port = c.port
            out[n.id] = await bg { var s = base; Probe.speed(&s, port: port, bytes: size); return s }
        }
        if !speedNodes.isEmpty { await recheckLocal() }
        // 测量途中电脑睡眠过，这一轮数据不可信，丢弃
        if Date().timeIntervalSince(start) - (ProcessInfo.processInfo.systemUptime - up) > 2 {
            notice = "测量途中电脑睡眠，已丢弃一轮数据"; return
        }
        // 本机断网的轮次不计数，轮到测速却没测成时下一轮补上
        if out.values.contains(where: { $0.status != "local_down" }) { sinceSpeed = due ? 1 : sinceSpeed + 1 }
        // 写入时才取运营商：刚启动时首轮测量期间它才查到。网卡变了就不记
        let net = NetStatus.shared.info, isp = net.iface == iface ? net.isp : ""
        let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "", xray = await bg { XrayCore.version() }
        for n in list {
            guard var s = out[n.id], unchanged(n.id) else { continue }
            s.isp = isp; s.app = app; s.xray = xray
            if s.status == "fail", s.localMs == nil, s.tcpMs == nil { s.status = "local_down" }
            do { try Files.append(s) } catch { notice = "写日志失败：\(error.localizedDescription)" }
            history[n.id, default: []].append(s)
            if history[n.id]!.count > Self.keep { history[n.id]!.removeFirst() }
            if speedNodes.contains(where: { $0.id == n.id }), s.status != "local_down", s.status != "app_error" {
                speeds[n.id, default: []].append(s)
                if speeds[n.id]!.count > Self.keepSpeed { speeds[n.id]!.removeFirst() }
            }
        }
    }
}

// MARK: - 界面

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

/// 折线图。横轴共 Monitor.keep 格，每格一轮测量，最右边是最近一轮；两张图用同样的格子，所以时间区间一致
struct Spark: View {
    /// value 为空画竖线：localDown 是本机断网，灰色；其余是线路的问题，红色
    struct Point: Equatable { let slot: Int; let value: Double?; var localDown = false; var time = Date.distantPast; var status = "ok" }
    /// 离横坐标 x 最近的一个点
    static func nearest(_ p: [Point], x: CGFloat, width: CGFloat) -> Point? {
        let slot = (x - 1) / max(width - 2, 1) * CGFloat(Monitor.keep - 1)
        return p.min { abs(CGFloat($0.slot) - slot) < abs(CGFloat($1.slot) - slot) }
    }
    /// 悬停提示：时间和数值，没有数值时说明原因。不是今天的带上日期
    static func label(_ p: Point, unit: String, now: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.isDate(p.time, inSameDayAs: now) ? "HH:mm" : "MM-dd HH:mm"
        let v = p.value.map { String(format: unit == "ms" ? "%.0f " : "%.1f ", $0) + unit }
            ?? ["fail": "断连", "local_down": "本机断网", "app_error": "监控程序出错"][p.status] ?? "没测到"
        return f.string(from: p.time) + "  " + v
    }
    let points: [Point]; let color: Color; let height: CGFloat
    /// 数值对应的高度，0 为底、1 为顶。不给时按最大值自动缩放
    var scale: ((Double) -> Double)?
    /// 在这个数值处画一条横虚线，要与 scale 一起用
    var guide: Double?
    var unit = ""
    /// 鼠标所在的横坐标
    @State private var hover: CGFloat?
    /// 延迟的纵轴：0–200 ms 占下半，200–800 ms 占上半，两段各自均匀；超过 800 ms 画在顶端
    static func delayHeight(_ ms: Double) -> Double { ms <= 200 ? max(ms, 0) / 400 : min(0.5 + (ms - 200) / 1200, 1) }
    /// 把历史里符合条件的轮次放到对应的格子
    static func points(_ h: [Sample], _ value: KeyPath<Sample, Double?>, where on: (Sample) -> Bool = { _ in true }) -> [Point] {
        h.enumerated().compactMap { i, s in on(s) ? Point(slot: Monitor.keep - h.count + i, value: s[keyPath: value], localDown: s.status == "local_down", time: s.time, status: s.status) : nil }
    }
    var body: some View {
        Canvas { ctx, size in
            let top = max(points.compactMap(\.value).max() ?? 1, 0.001) * 1.1
            if let guide, let scale {   // 先画，压在折线下面
                let y = 1 + (size.height - 2) * (1 - scale(guide))
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                           with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            var p = Path(), drawing = false
            for q in points {
                let x = 1 + (size.width - 2) * CGFloat(q.slot) / CGFloat(Monitor.keep - 1)
                if let v = q.value {
                    // 固定纵轴时上下各留 1 点，贴着顶端的线不会被裁掉一半
                    let pt = CGPoint(x: x, y: scale.map { 1 + (size.height - 2) * (1 - $0(v)) } ?? size.height * (1 - v / top))
                    if drawing { p.addLine(to: pt) } else { p.move(to: pt); p.addLine(to: CGPoint(x: x + 0.5, y: pt.y)) }
                    drawing = true
                } else {
                    drawing = false
                    ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(q.localDown ? .gray.opacity(0.45) : .red.opacity(0.35)))
                }
            }
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            if let hover, let q = Self.nearest(points, x: hover, width: size.width) {
                let x = 1 + (size.width - 2) * CGFloat(q.slot) / CGFloat(Monitor.keep - 1)
                ctx.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(.primary.opacity(0.5)))
                if let v = q.value {
                    let y = scale.map { 1 + (size.height - 2) * (1 - $0(v)) } ?? size.height * (1 - v / top)
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(color))
                }
            }
        }
        .frame(height: height)
        .overlay { HoverX { if hover != $0 { hover = $0 } } }
        .overlay {
            GeometryReader { g in
                if let hover, let q = Self.nearest(points, x: hover, width: g.size.width) {
                    AboveAt(x: 1 + (g.size.width - 2) * CGFloat(q.slot) / CGFloat(Monitor.keep - 1)) {
                        Text(Self.label(q, unit: unit)).font(.system(size: height < 30 ? 10 : 11, weight: .medium)).monospacedDigit().fixedSize()
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .windowBackgroundColor)))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.2)))
                    }
                }
            }.allowsHitTesting(false)
        }
    }
}

struct Metric: View {
    let title: String, value: String, unit: String, detail: String, help: String
    let points: [Spark.Point]; let color: Color; let compact: Bool
    var scale: ((Double) -> Double)?
    var guide: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 4) {
            // 说明只挂在文字上：图上悬停时显示的是数值，两种提示不能叠在一起
            Text(title).font(compact ? .system(size: 9) : .caption).foregroundStyle(.secondary).help(help)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: compact ? 15 : 24, weight: .semibold)).monospacedDigit()
                Text(unit).font(compact ? .system(size: 9) : .caption).foregroundStyle(.secondary)
            }.help(help)
            Spark(points: points, color: color, height: compact ? 24 : 34, scale: scale, guide: guide, unit: unit)
            Text(detail).font(compact ? .system(size: 9) : .caption).foregroundStyle(.secondary).monospacedDigit().help(help)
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

/// 延迟和下载速度的数值与折线图，主窗口和悬浮窗共用
struct NodeCharts: View {
    @ObservedObject var m: Monitor
    let node: Node; let compact: Bool
    private func clock(_ d: Date) -> String { d.formatted(date: Calendar.current.isDateInToday(d) ? .omitted : .abbreviated, time: .shortened) }
    private func stats(_ v: [Double]) -> String {
        guard !v.isEmpty else { return "暂无数据" }
        return String(format: "平均 %.0f · 最低 %.0f · 最高 %.0f", v.reduce(0, +) / Double(v.count), v.min()!, v.max()!)
    }
    var body: some View {
        let h = m.history[node.id] ?? [], last = m.latest(node.id), sp = m.speeds[node.id]?.last
        let range = h.first.map { " · " + clock($0.time) + " 至 " + clock(h.last!.time) } ?? ""
        let tested = h.filter(\.tested).compactMap(\.mbps), when = sp.map { clock($0.time) + " 测" } ?? "暂无数据"
        let delay = stats(h.compactMap(\.delayMs)) + range
        FourToOne(spacing: compact ? 10 : 24) {
            Metric(title: "延迟", value: last?.delayMs.map { String(format: "%.0f", $0) } ?? "–", unit: "ms", detail: delay, help: delay + "\n纵轴：中间是 200 ms，顶端是 800 ms 及以上\n横虚线：250 ms，达到后亮黄灯\n红色竖线：线路断连或没测到；灰色竖线：本机断网",
                   points: Spark.points(h, \.delayMs), color: .blue, compact: compact, scale: Spark.delayHeight, guide: Check.slowMs)
            Metric(title: "下载速度", value: sp?.mbps.map { String(format: compact && $0 >= 10 ? "%.0f" : "%.1f", $0) } ?? "–", unit: "Mbps", detail: when,
                   help: stats(tested) + " · 最近一次 " + when, points: Spark.points(h, \.mbps, where: \.tested), color: .teal, compact: compact)
        }
    }
}

/// 名称旁边的地址和状态，首页和监控页共用
struct NodeStatus: View {
    @ObservedObject var m: Monitor
    let node: Node
    var body: some View {
        let last = m.latest(node.id)
        let (label, color): (String, Color) = {
            guard node.enabled else { return ("已停止", .secondary) }
            switch last?.status {
            case nil: return ("等待首次结果", .secondary)
            case "ok": return ("正常", .green)
            case "partial": return ("部分失败", .orange)
            case "local_down": return ("本机断网", .orange)
            case "app_error": return ("监控程序出错", .orange)
            default: return ("断连", .red)
            }
        }()
        HStack(spacing: 8) {
            Text((try? VlessLink(node.link)).map { "\($0.host):\(String($0.port))" } ?? "").foregroundStyle(.secondary).font(.callout)
            Circle().fill(color).frame(width: 9, height: 9)
            Text(label).font(.callout).foregroundStyle(color)
        }
    }
}

/// 延迟、下载速度、折线图和最近一次结果，首页和监控页共用
struct NodeMetrics: View {
    @ObservedObject var m: Monitor
    let node: Node
    var body: some View {
        let h = m.history[node.id] ?? [], last = m.latest(node.id)
        VStack(alignment: .leading, spacing: 12) {
            NodeCharts(m: m, node: node, compact: false)
            HStack {
                Text(last.map { "最近一次 " + $0.time.formatted(date: .omitted, time: .standard) } ?? "还没有测量")
                if let t = last?.tcpMs { Text(String(format: "· 直连服务器 %.0f ms", t)) }
                if !h.isEmpty { Text("· 最近 \(h.count) 次成功 \(h.filter { $0.status == "ok" }.count) 次") }
                if let e = last?.error, !e.isEmpty { Text("· " + e).foregroundStyle(.red).lineLimit(1) }
            }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

/// v2rayN 当前使用的线路
struct CurrentTag: View {
    var body: some View {
        Text("当前").font(.caption.weight(.medium)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor)).help("v2rayN 当前使用的线路")
    }
}

/// 列表里还有地址和端口都相同的节点
struct DuplicateTag: View {
    var body: some View {
        Text("重复").font(.caption.weight(.medium)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.orange)).help("列表里还有地址和端口都相同的节点")
    }
}

struct NodeCard: View {
    @ObservedObject var m: Monitor
    let node: Node
    @ObservedObject var net = NetStatus.shared
    @State private var confirm = false
    @State private var renaming = false
    @State private var newName = ""
    private func icon(_ image: String, _ help: String, _ off: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: image) }.buttonStyle(.borderless).help(help).accessibilityLabel(help).disabled(off)
    }
    private func rename() { if let e = m.rename(node.id, to: newName) { m.notice = e } }
    var body: some View {
        let i = m.nodes.firstIndex(of: node) ?? 0, twins = m.duplicates(of: node)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(node.name).font(.headline).lineLimit(1)
                if net.isCurrent(node) { CurrentTag() }
                if !twins.isEmpty { DuplicateTag() }
                icon("pencil", "重命名") { newName = node.name; renaming = true }
                NodeStatus(m: m, node: node)
                Spacer()
                Toggle("监控", isOn: Binding(get: { node.enabled }, set: { m.set(node.id, $0) })).toggleStyle(.switch)
                icon("arrow.up.to.line", "置顶", i == 0) { withAnimation { m.move(node.id, to: 0) } }
                icon("arrow.up", "上移", i == 0) { withAnimation { m.move(node.id, to: i - 1) } }
                icon("arrow.down", "下移", i == m.nodes.count - 1) { withAnimation { m.move(node.id, to: i + 1) } }
                icon("trash", "删除节点") { confirm = true }
            }
            if !twins.isEmpty {
                Text("与“\(twins.map(\.name).joined(separator: "”“"))”地址和端口相同，是同一个节点，统计时合并。可以删掉多余的，历史记录会保留。")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            NodeMetrics(m: m, node: node)
        }
        .card()
        .alert("重命名线路", isPresented: $renaming) {
            TextField("名称", text: $newName).onSubmit(rename)
            Button("保存", action: rename)
            Button("取消", role: .cancel) {}
        } message: { Text("只改显示的名称，不影响历史记录和统计。") }
        .confirmationDialog("删除“\(node.name)”？已写入的日志会保留。", isPresented: $confirm) {
            Button("删除", role: .destructive) { m.remove(node.id) }
            Button("取消", role: .cancel) {}
        }
    }
}

struct MonitorView: View {
    @ObservedObject var m: Monitor
    @State private var link = ""
    @State private var adding = false
    private func add() {
        guard !adding, !link.isEmpty else { return }
        adding = true
        Task { if await m.add(link) { link = "" }; adding = false }
    }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("粘贴 vless:// 链接", text: $link).textFieldStyle(.roundedBorder).onSubmit(add)
                    Button("添加节点", action: add).disabled(link.isEmpty || adding)
                    Button("一键从 v2rayN 导入") {
                        adding = true
                        Task { await m.importV2rayN(); adding = false }
                    }.disabled(adding)
                }
                if !m.notice.isEmpty { Text(m.notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            }.padding(16)
            Divider()
            if m.nodes.isEmpty {
                VStack(spacing: 6) {
                    Text("还没有节点").font(.headline)
                    Text("粘贴 vless:// 链接，或一键从 v2rayN 导入。").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView { VStack(spacing: 12) { ForEach(m.nodes) { NodeCard(m: m, node: $0) } }.padding(16) }
            }
            Divider()
            HStack(spacing: 12) {
                Button("全部开启") { m.setAll(true) }.disabled(m.nodes.allSatisfy(\.enabled))
                Button("全部停止") { m.setAll(false) }.disabled(m.active.isEmpty)
                Picker("每次测速下载", selection: $m.sizeMB) {
                    ForEach([1, 2, 5, 10, 25], id: \.self) { Text("\($0) MB").tag($0) }
                }.fixedSize()
                Text(m.active.isEmpty ? "未在监控" : (m.busy ? "正在测量…" : "每分钟测延迟，每 \(Probe.speedEvery) 分钟测速") + String(format: "，约 %.1f GB/天", m.dailyGB))
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("打开日志文件夹") { NSWorkspace.shared.open(Files.logs) }
            }.padding(12)
        }
    }
}

struct ContentView: View {
    @ObservedObject var m = Monitor.shared
    // 启动时从首页开始；-page 启动参数只用于测试
    @State private var page = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["page"] as? String ?? "home"
    var body: some View {
        VStack(spacing: 0) {
            NoCoreBanner(compact: false)
            UpdateBanner(compact: false)
            switch page {
            case "monitor": MonitorView(m: m)
            case "stats": StatsView(m: m)
            default: HomeView(m: m) { page = "monitor" }
            }
        }
        .frame(minWidth: 780, minHeight: 480)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("页面", selection: $page) { Text("首页").tag("home"); Text("监控").tag("monitor"); Text("统计").tag("stats") }
                    .pickerStyle(.segmented).labelsHidden()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        let e = NSAppleEventManager.shared().currentAppleEvent
        let login = e?.eventID == kAEOpenApplication && e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        MainActor.assumeIsolated {
            StatusBar.shared.start()
            if login { Windows.shared.openAtLogin() } else { Windows.shared.open() }
            LoginItem.shared.enableOnce(); Notifier.shared.start()
            if !Files.testing { Updater.shared.start() }
        }
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated { Windows.shared.open() }; return false
    }
    func applicationDidBecomeActive(_ n: Notification) { MainActor.assumeIsolated { LoginItem.shared.refresh() } }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply { MainActor.assumeIsolated { Windows.shared.quitting = true }; return .terminateNow }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { Monitor.shared.shutdown() } }
}

@main
struct ProxyMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var d
    var body: some Scene {
        // 窗口和状态栏由 Windows、StatusBar 管理；这里只为得到标准菜单（复制粘贴、退出等）
        Settings { EmptyView() }.commands { CommandGroup(replacing: .appSettings) {} }
    }
}
