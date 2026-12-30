import AppKit
// 直接驱动 Monitor 的开关和测量逻辑，由 run.sh 编译运行。每个场景单独一个进程和隔离目录
import Foundation

@main struct T {
    nonisolated(unsafe) static var bad = false
    static func check(_ n: String, _ ok: Bool, _ x: String = "") { print(ok ? "PASS" : "FAIL", n, x); if !ok { bad = true } }
    static func count(_ args: String) -> Int {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", String(getpid())] + args.split(separator: " ").map(String.init); p.standardOutput = o; try! p.run()
        return String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").count
    }
    static var caf: Int { count("-x caffeinate") }
    static var cores: Int { count("-f stdin:") }
    static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    static func rows() -> [[String]] {
        let f = (try? FileManager.default.contentsOfDirectory(at: Files.logs, includingPropertiesForKeys: nil)) ?? []
        return f.flatMap { (try? String(contentsOf: $0, encoding: .utf8))?.split(whereSeparator: \.isNewline).dropFirst().map { Stats.fields($0) } ?? [] }
    }

    @MainActor static func round(_ m: Monitor) async {
        while m.busy { await wait(0.02) }
        m.nextRun = Date(); m.tick(); while m.busy { await wait(0.02) }
    }

    @MainActor static func main() async {
        XrayCore.override = URL(fileURLWithPath: CommandLine.arguments[1])
        switch CommandLine.arguments[2] {
        case "caffeinate":
            let m = Monitor(), ids = m.nodes.map(\.id)
            func c(_ n: String, _ want: Int) async { await wait(0.3); let g = caf; check("caffeinate " + n, g == want, "\(g)") }
            check("启动时全部开启", m.nodes.count == 2 && m.active.count == 2); await c("启动后", 1)
            m.nextRun = Date(); m.tick(); m.setAll(false); await wait(2); await c("一轮刚触发时全部停止", 0)
            m.set(ids[0], true); await c("开启一个", 1); m.set(ids[1], true); await c("再开一个不重复", 1)
            m.set(ids[0], false); await c("关掉一个", 1); m.set(ids[1], false); await c("关掉最后一个", 0)
            for _ in 0..<30 { m.setAll(true); m.setAll(false) }; await c("快速开关后停止", 0)
            m.remove(ids[0]); m.set(ids[1], true); await c("删一个留一个", 1); m.remove(ids[1]); await c("删除最后一个", 0)
            m.shutdown()
        case "fresh":
            let m = Monitor(); await wait(1.5)
            check("初次安装没有节点，也不监控", m.nodes.isEmpty && m.shownNode(nil) == nil && m.linesCheck.light == .none && caf == 0 && cores == 0)
            m.shutdown()
        case "float":
            _ = NSApplication.shared
            Files.store.removePersistentDomain(forName: "local.proxymonitor.test")
            let f = Windows.shared
            func up() -> [Bool] { [f.window?.isVisible ?? false, f.panel?.isVisible ?? false] }
            f.open(); await wait(0.8); check("首次打开主窗口", up() == [true, false] && f.window!.frame.width >= 780, "\(f.window!.frame.size)")
            f.show(.float); await wait(0.8); check("打开悬浮窗，主窗口关闭", up() == [false, true])
            f.show(.main); await wait(0.4); check("打开主窗口，悬浮窗关闭", up() == [true, false])
            f.window!.performClose(nil); await wait(0.3); check("关掉主窗口后都不显示", up() == [false, false])
            f.openAtLogin(); await wait(0.8); check("上次是主窗口，开机自启打开悬浮窗", up() == [false, true] && f.style == .main)
            f.closePanel(); f.open(); await wait(0.3); check("再打开仍是主窗口", up() == [true, false])
            f.openAtLogin(); f.open(); await wait(0.4); check("自启后再打开，仍是上次用的主窗口", up() == [true, false])
            f.show(.float); f.closePanel(); f.openAtLogin(); await wait(0.8); check("上次隐藏了悬浮窗，开机自启也打开", up() == [false, true] && f.style == .float)
            let p = f.panel!, top = p.frame.maxY
            check("浮在最上层、跨桌面、可进全屏", p.level.rawValue > NSWindow.Level.floating.rawValue && p.isVisible && p.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
            check("不抢焦点、窗口透明", p.styleMask.contains(.nonactivatingPanel) && !p.canBecomeMain && !p.isOpaque && !p.hidesOnDeactivate)
            check("尺寸紧凑", p.frame.width == FloatingView.width && p.frame.height > 40 && p.frame.height < 180, "\(p.frame.size)")
            check("默认完整显示在屏幕内", NSScreen.screens.contains { $0.frame.contains(p.frame) })
            func trackers(_ v: NSView) -> [HoverX.Tracker] { (v as? HoverX.Tracker).map { [$0] } ?? v.subviews.flatMap(trackers) }
            let tr = trackers(p.contentView!)
            check("悬停在后台也响应，且不挡拖动", tr.count == 1 && tr.allSatisfy { t in t.hitTest(.zero) == nil && t.bounds.width == FloatingView.width - 20 && t.trackingAreas.contains { $0.options.isSuperset(of: [.activeAlways, .mouseMoved]) } }, "\(tr.map(\.bounds.size))")
            // 向窗口自身发送模拟点击，不动用户的鼠标
            func click(_ x: CGFloat) async {
                let at = NSPoint(x: p.frame.width - x, y: p.frame.height - 16)
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    p.sendEvent(NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!); await wait(0.1)
                }
                await wait(0.3)
            }
            await click(18); check("点叉关闭", up() == [false, false])
            // 状态栏菜单
            let bar = StatusBar.shared; bar.start(); let menu = bar.item!.menu!
            func titles() -> [String] { bar.menuNeedsUpdate(menu); return menu.items.filter { !$0.isSeparatorItem }.map(\.title) }
            func pick(_ i: Int) async { bar.menuNeedsUpdate(menu); menu.performActionForItem(at: i); await wait(0.4) }
            check("菜单：都没显示", titles() == ["显示悬浮窗", "显示主窗口", "检查更新", "退出"])
            await pick(0); check("菜单显示悬浮窗，位置不变", up() == [false, true] && p.frame.maxY == top && titles() == ["隐藏悬浮窗", "显示主窗口", "检查更新", "退出"])
            await pick(1); check("菜单显示主窗口，悬浮窗收起", up() == [true, false] && titles() == ["显示悬浮窗", "隐藏主窗口", "检查更新", "退出"])
            await pick(0); check("菜单显示悬浮窗，主窗口收起", up() == [false, true])
            await click(44); check("点返回，切到主窗口", up() == [true, false])
            await pick(1); check("菜单隐藏主窗口", up() == [false, false] && titles()[1] == "显示主窗口")
            await pick(0); await pick(0); check("菜单隐藏悬浮窗", up() == [false, false])
            Updater.shared.latest = "9.9"; check("有新版时菜单第一项是下载", titles() == ["下载新版 9.9", "显示悬浮窗", "显示主窗口", "检查更新", "退出"])
            f.show(.float); await wait(0.5); let tall = p.frame
            Updater.shared.latest = nil; await wait(0.5); let short = p.frame
            Updater.shared.latest = "9.9"; await wait(0.5)
            check("悬浮窗横幅出现时变高、收起时还原，顶边不动", tall.height > short.height + 15 && p.frame == tall && abs(tall.maxY - short.maxY) < 1, "\(tall) \(short)")
            Updater.shared.latest = nil; await wait(0.3); f.closePanel(); check("没有新版时菜单照旧", titles() == ["显示悬浮窗", "显示主窗口", "检查更新", "退出"])
            Files.store.removePersistentDomain(forName: "local.proxymonitor.test")
            Monitor.shared.shutdown()
        case "alert":
            let suite = "local.proxymonitor.unittest", d = UserDefaults(suiteName: suite)!; d.removePersistentDomain(forName: suite)
            var now = Light.green, posts = 0, clears = 0, allowed = true
            func make() -> IPv6Alert { IPv6Alert(delay: 0.1, store: d, recheck: { Check(light: now) }, post: { _ in if allowed { posts += 1 }; return allowed }, clear: { clears += 1 }) }
            var a = make()
            func see(_ l: Light, _ s: Double = 0.4) async { now = l; a.feed(l); await wait(s) }
            await see(.green); check("一开始就通过，不提醒", posts == 0)
            await see(.red); check("变为不通过，提醒一次", posts == 1)
            for _ in 0..<5 { await see(.red, 0.15) }; check("反复检测不再提醒", posts == 1)
            await see(.none); await see(.red); check("中途断网再恢复，不重复提醒", posts == 1)
            a = make(); await see(.red); check("重启 App 后不重复提醒", posts == 1)
            await see(.green, 0.03); await see(.red); check("短暂误判为通过，不重复提醒", posts == 1 && clears == 0)
            await see(.green); await see(.red); check("改对后再次出错，重新提醒", posts == 2 && clears == 1)
            await see(.green); await see(.red, 0.03); await see(.green); check("短暂误判为不通过，不提醒", posts == 2)
            a.feed(.red); now = .green; await wait(0.4); check("复查结果不一致，不提醒", posts == 2)
            allowed = false; await see(.red); allowed = true; await see(.red); check("没有权限时不算提醒过，授权后补上", posts == 3)
            now = .green; a.feed(.green); await wait(0.4); now = .red
            for _ in 0..<4 { a.feed(.red); await wait(0.04) }; await wait(0.2); check("等待期间反复检测不会推迟提醒", posts == 4)
            d.removePersistentDomain(forName: suite)
        case "rename":
            Files.prepare()
            let ns = try! Files.loadNodes(), a = ns[0], b = ns[1], now = Date()
            for (i, n) in [a, b, a, a].enumerated() {
                var s = Sample(); s.time = now.addingTimeInterval(Double(i) * 60 - 600); s.node = n.name; s.server = n.server; s.delayMs = 100; try! Files.append(s)
            }
            var m = Monitor(); m.setAll(false); while m.busy { await wait(0.05) }; await wait(0.5)
            check("拒绝空名和重名", m.rename(a.id, to: "  ") != nil && m.rename(a.id, to: b.name) != nil && m.nodes[0].name == a.name)
            check("改名两次", m.rename(a.id, to: " 新加坡 ") == nil && m.rename(a.id, to: "SG|主,\"线\"") == nil && m.nodes[0].name == "SG|主,\"线\"")
            check("别的线路用过的旧名可以再用", m.rename(b.id, to: a.name) == nil && m.rename(b.id, to: b.name) == nil)
            func st() -> [NodeStats] { let d = Stats.lastDays(2); return try! Stats.load(from: d.0, to: d.1, nodes: m.nodes).nodes }
            check("统计并入新名", st().map(\.node) == [m.nodes[0].name, b.name] && st().map(\.tests) == [3, 1], "\(st().map(\.tests))")
            m.move(b.id, to: 0); check("置顶，统计页顺序一致", m.nodes.map(\.id) == [b.id, a.id] && st().map(\.node).first == b.name)
            m.move(b.id, to: 5); m.move(a.id, to: -1); check("越界不动", m.nodes.map(\.id) == [b.id, a.id])
            m.shutdown()
            m = Monitor(); m.nextRun = nil; await wait(1)
            check("重启后名称、顺序、折线图都保留", m.nodes.map(\.id) == [b.id, a.id] && m.nodes[1].name == "SG|主,\"线\"" && m.history[a.id]?.count == 3)
            // 删掉再加回来：新的 id 和用户 ID，地址端口不变
            let back = Node(name: "回来", link: a.link.replacingOccurrences(of: "11111111-", with: "99999999-"))
            m.remove(a.id); m.nodes.append(back); await m.restoreHistory([back])
            check("删掉重新导入、换用户 ID，折线图和统计都接上", back.link != a.link && m.history[back.id]?.count == 3 && st().first { $0.node == "回来" }?.tests == 3 && m.duplicates(of: back).isEmpty)
            m.nodes.append(a); m.nodes[m.nodes.count - 1].name = "SG|主,\"线\""; await m.restoreHistory([a])
            check("地址端口相同的标为重复，其他的不标", m.duplicates(of: back).map(\.id) == [a.id] && m.duplicates(of: a).map(\.id) == [back.id] && m.duplicates(of: b).isEmpty)
            m.remove(back.id)
            check("改回原名", m.rename(a.id, to: a.name) == nil && st().first { $0.node == a.name }?.tests == 3)
            m.shutdown()
        case "restore":
            // 每 5 分钟一条，共 300 条（25 小时），每 6 条带一次测速；最后一条在 1 小时前
            Files.prepare()
            let ns = try! Files.loadNodes(), l = try! VlessLink(ns[0].link)
            let end = Date().addingTimeInterval(-3600)
            for i in 0..<300 {
                var s = Sample(); s.time = end.addingTimeInterval(Double(i - 299) * 300); s.node = ns[0].name; s.server = "\(l.host):\(l.port)"
                s.delayMs = Double(i); if i % 6 == 0 { s.mbps = Double(i) }; if i == 285 { s.status = "fail"; s.delayMs = nil; s.error = "延迟：超时" }
                try! Files.append(s)
            }
            let m = Monitor(), id = ns[0].id; m.nextRun = nil; await wait(1.5)
            let h = m.history[id] ?? [], sp = m.speeds[id] ?? []
            check("重启后恢复最近 24 小时，顺序正确，跨天", (276...277).contains(h.count) && h.last?.delayMs == 299 && zip(h, h.dropFirst()).allSatisfy { $0.time < $1.time }, "\(h.count)")
            check("失败的那次仍是断点", h[h.count - 15].status == "fail" && h[h.count - 15].delayMs == nil)
            check("恢复测速记录", sp.map(\.mbps) == stride(from: 24.0, to: 300, by: 6).map { $0 })
            let ax = Spark.Axis.last24h(), sl = Spark.points(h, \.mbps, in: ax, where: \.tested), dl = Spark.points(h, \.delayMs, in: ax)
            check("两张图按同一时间轴定位", sl.count == sp.count && sl.allSatisfy { q in dl.contains { $0.time == q.time } } && abs(ax.x(h.last!.time, 1442) - 1381) < 2)
            func at(_ ago: Double, _ ms: Double) -> Sample { var s = Sample(); s.time = Date().addingTimeInterval(-ago); s.delayMs = ms; return s }
            let keepH = m.history[id]
            m.history[id] = [at(310, 900), at(290, 300), at(10, 90)]; check("延迟灯只看 5 分钟内", m.recent(id).map(\.delayMs) == [300, 90] && Check.delay(recent: m.recent(id)).light == .yellow)
            m.history[id] = [at(290, 300), at(200, 90)]; check("当前结果太旧时没有结论", m.recent(id).isEmpty)
            m.history[id] = keepH
            check("1 小时前的结果不当成现状", m.latest(id) == nil && m.linesCheck.light == .none)
            await round(m); let h2 = m.history[id] ?? []
            check("新结果接在旧数据后面", h2.count >= h.count && h2[h2.count - 2].delayMs == 299 && m.latest(id) != nil && h2.first!.time > Date().addingTimeInterval(-86400))
            m.shutdown()
        case "home":
            let m = Monitor(); m.nodes.append(Node(name: "bad", link: "vless://11111111-2222-3333-4444-555555555555@127.0.0.1:1?type=tcp", enabled: true))
            func k(_ i: Int) -> String? { try? VlessLink(m.nodes[i].link).key }
            check("首轮前没有结论", m.linesCheck.light == .none)
            await round(m); check("有通有不通为黄", m.linesCheck == Check(light: .yellow, detail: "2 / 3 条线路正常"))
            check("展示 v2rayN 当前线路", m.shownNode(k(1))?.id == m.nodes[1].id)
            check("当前线路不在列表时展示第一条", m.shownNode("x")?.id == m.nodes[0].id && m.shownNode(nil)?.id == m.nodes[0].id)
            m.set(m.nodes[1].id, false); check("当前线路没在监控时展示第一条", m.shownNode(k(1))?.id == m.nodes[0].id)
            m.shutdown()
            let n = NetInfo.load(tun: V2rayN.settings()?.tun ?? false), aaaa = Net.resolve("ipv6.ddnspod.com", iface: n.iface, v6: true)
            check("本机网络信息", !n.v4Local.isEmpty && !n.v4Public.isEmpty && n.mac.count == 17 && n.hardwareMac.count == 17, "\(n.kind) IPv6=\(n.ipv6)")
            check("查到运营商", !n.isp.isEmpty, "\(n.isp) 泄露实测=\(n.leak)")
            let up2 = await Updater.resolve(Updater.fresh("XTLS/Xray-core"))
            check("能从 GitHub 查到最新版本", up2.flatMap(Updater.version) != nil, up2?.lastPathComponent ?? "没连上")
            let mine = await Updater.resolve(Updater.fresh()); print("    本仓库：", mine?.path ?? "没连上")
            check("AAAA 查询", aaaa.map { NetInfo.parseIP($0, v6: true) != nil } ?? false, aaaa ?? "")
        case "v2rayn":
            // 本机真实的 v2rayN 数据
            let before = try! Data(contentsOf: V2rayN.dir.appendingPathComponent("guiNDB.db")), r = try! V2rayN.lines(), st = V2rayN.settings()
            check("读到 v2rayN 线路和当前线路", !r.lines.isEmpty && st?.currentKey != nil, "\(r.lines.count) 条 VLESS，TUN=\(st!.tun) IPv6=\(st!.ipv6)")
            let m = Monitor(), had = m.nodes.count
            await m.importV2rayN(); print("   ", m.notice)
            check("只导入没有的，并开始监控", m.nodes.count == r.lines.count && m.active.count == m.nodes.count && had == 2)
            await m.importV2rayN(); print("   ", m.notice); check("再导入一次不重复", m.nodes.count == r.lines.count)
            m.setAll(false); while m.busy { await wait(0.05) }
            check("没有改动 v2rayN 的数据", try! Data(contentsOf: V2rayN.dir.appendingPathComponent("guiNDB.db")) == before)
            m.shutdown()
        case "logic":         // 纯逻辑，不联网、不需要 Xray 和 v2rayN
            let day0 = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10))!
            func at0(_ min: Double) -> Date { day0.addingTimeInterval(min * 60) }
            let td = Spark.Axis.today(at0(600)), roll = Spark.Axis.last24h(at0(600))
            check("今天的横轴是 0 到 24 点，6 点在四分之一处", td.start == day0 && td.span == 86400 && td.x(at0(360), 402) == 101 && td.time(101, 402) == at0(360) && td.time(9999, 402) == at0(1440))
            check("主窗口的横轴是最近 24 小时，只取范围内的", roll.end == at0(600) && Spark.points([at0(-900), at0(-800), at0(600)].map { var s = Sample(); s.time = $0; return s }, \.delayMs, in: roll).count == 2)
            check("竖线合并后不重叠", Spark.bars([10, 10.5, 11, 50]).map { [$0.x, $0.width] } == [[9.25, 2.5], [49.25, 1.5]])
            check("从下一个整分钟开始", Monitor.nextMinute(at0(1).addingTimeInterval(12.3)) == at0(2) && Monitor.nextMinute(at0(1)) == at0(2))
            typealias L = Light
            let rule: [([L], L)] = [([.green, .green, .green], .green), ([.green, .yellow, .green], .yellow), ([.green, .yellow, .yellow], .yellow), ([.yellow, .yellow, .yellow], .yellow),
                                    ([.red, .green, .green], .red), ([.yellow, .yellow, .red], .red), ([.none, .yellow, .none], .yellow), ([.none, .green, .none], .green)]
            check("悬浮窗底色规则", rule.allSatisfy { Check.overall($0.0) == $0.1 })
            func t(_ s: String?, _ d: Double?, _ v: Double?, _ x: Light, _ a: Bool, _ b: Bool, _ c: Bool, isp: String? = nil) -> [MenuBar.Item] { MenuBar.items(status: s, delay: d, mbps: v, lights: c ? [("IPv6", x)] : [], isp: isp ?? "", showDelay: a, showSpeed: b, showISP: isp != nil) }
            typealias I = MenuBar.Item
            check("状态栏各项", t("ok", 97.6, 21.4, .green, true, true, true) == [I(top: "98", unit: "ms"), I(top: "21", unit: "Mbps"), I(light: .green, unit: "IPv6")]
                && t("fail", nil, 7.34, .red, true, true, false) == [I(top: "断连", unit: "ms"), I(top: "7.3", unit: "Mbps")]
                && t(nil, nil, nil, .none, true, false, false) == [I(top: "–", unit: "ms")] && t("ok", 1, 1, .green, false, false, false).isEmpty)
            let five = MenuBar.items(status: "ok", delay: 1, mbps: 1, lights: MenuBar.lights.map { ($0.name, .red) }, isp: "", showDelay: false, showSpeed: false, showISP: false)
            check("状态栏五个灯，顺序同悬浮窗，默认只开 IPv6", five.map(\.unit) == ["Tun", "IPv6", "网络", "延迟", "良率"] && five.allSatisfy { $0.light == .red } && MenuBar.lights.filter { MenuBar.defaultOn($0.key) }.map(\.name) == ["IPv6"] && MenuBar.defaultOn(MenuBar.delayKey))
            check("状态栏运营商", t("ok", 1, 1, .green, false, false, false, isp: "联通") == [I(top: "联通", unit: "运营商")]
                && t("ok", 1, 1, .green, false, false, false, isp: "") == [I(top: "–", unit: "运营商")] && t("ok", 1, 1, .green, false, false, false, isp: "Long Carrier Inc")[0].top == "Long Ca…")
            func w(_ d: Double) -> CGFloat { MenuBar.image(t("ok", d, 20, .green, true, true, true)).size.width }
            check("数字变化时状态栏宽度不变", w(8) == w(98) && w(98) == w(888), "\(w(98)) pt")
            check("IP 解析", NetInfo.parseIP("fl=1\nip=1.2.3.4\nts=1", v6: false) == "1.2.3.4" && NetInfo.parseIP("240e:1::5\n", v6: true) == "240e:1::5" && NetInfo.parseIP("<html>", v6: false) == nil)
            check("公网 IPv6 判断", NetInfo.isGlobalV6("240e:3b7::1") && !NetInfo.isGlobalV6("fe80::1") && !NetInfo.isGlobalV6("fd00::1") && !NetInfo.isGlobalV6("2::1"))
            // 检测规则
            func v6(_ has: Bool, _ on: Bool?, _ iface: String = "en0") -> Light {
                var n = NetInfo(); n.iface = iface; if has { n.v6Local = "240e::1"; n.leak = .safe }
                return Check.ipv6(n, on.map { V2rayN.Settings(tun: true, ipv6: $0) }).light
            }
            check("IPv6 检测四种组合", v6(true, true) == .green && v6(false, false) == .green && v6(true, false) == .red && v6(false, true) == .red)
            check("读不到设置或未联网时不下结论", v6(true, nil) == .none && v6(false, true, "") == .none)
            func d(_ ms: Double?, _ st: String = "ok") -> Light { var s = Sample(); s.delayMs = ms; s.status = st; return Check.delay(s).light }
            check("延迟分档", d(249.9) == .green && d(250) == .yellow && d(799.9) == .yellow && d(800) == .red && d(nil, "fail") == .red && d(nil, "local_down") == .red)
            func worst(_ v: [(Double?, String)]) -> Check { Check.delay(recent: v.map { var s = Sample(); s.delayMs = $0.0; s.status = $0.1; return s }) }
            check("延迟灯取近 5 分钟最糟", worst([(90, "ok"), (917, "ok"), (300, "ok"), (92, "ok")]) == Check(light: .red, detail: "当前 92 ms，5 分钟内最差 917 ms")
                && worst([(300, "ok"), (260, "ok"), (92, "ok")]) == Check(light: .yellow, detail: "当前 92 ms，5 分钟内最差 300 ms") && worst([(90, "ok"), (92, "ok")]) == Check(light: .green, detail: "92 ms"))
            check("延迟灯：断连过为红，没测到为黄，当前最糟时照旧", worst([(nil, "fail"), (92, "ok")]) == Check(light: .red, detail: "当前 92 ms，5 分钟内有断连") && worst([(nil, "partial"), (92, "ok")]).light == .yellow
                && worst([(92, "ok"), (nil, "fail")]).detail == "断连" && worst([(300, "ok"), (250, "ok")]) == Check(light: .yellow, detail: "250 ms") && worst([]).light == .none
                && worst([(900, "ok"), (nil, "partial")]).detail == "当前没测到延迟，5 分钟内最差 900 ms")
            check("延迟灯：恢复后不计以前的本机断网", worst([(nil, "local_down"), (nil, "app_error"), (92, "ok")]).light == .green && worst([(92, "ok"), (nil, "local_down")]).light == .red)
            check("线路良率", Check.lines(["ok", "partial"]).light == .green && Check.lines(["fail", "fail"]).light == .red && Check.lines(["ok", "fail"]).light == .yellow)
            // 链接转换与去重
            func same(_ a: String, _ b: String) -> Bool { (try? VlessLink(a).key) == (try? VlessLink(b).key) }
            let u = "vless://11111111-2222-3333-4444-555555555555@A.com:443?"
            check("只有名字或写法不同，视为同一条", same(u + "type=tcp&security=tls&sni=a.com&encryption=none&headerType=none#甲", u.lowercased() + "sni=a.com&security=tls&type=raw&allowInsecure=0#乙"))
            check("参数不同，视为两条", !same(u + "security=tls&sni=a.com", u + "security=tls&sni=b.com") && !same(u + "security=tls", u.replacingOccurrences(of: "443", with: "8443") + "security=tls"))
            let l = V2rayN.link(["Password": "p+1", "Address": "2001:db8::1", "Port": "443", "Network": "xhttp", "StreamSecurity": "tls", "Alpn": "h2,http/1.1", "Remarks": "a#b",
                                 "TransportExtra": #"{"Path":"/x?y=1&z","Host":"h.com","XhttpMode":"auto","XhttpExtra":"{\"a\": 1}"}"#])!
            let x = try! VlessLink(l)
            check("特殊字符不丢失", x.id == "p+1" && x.host == "2001:db8::1" && x.name == "a#b" && x.q["path"] == "/x?y=1&z" && x.q["alpn"] == "h2,http/1.1" && x.q["extra"] == #"{"a": 1}"#)
            func car(_ s: String, _ gbk: Bool = false) -> String {
                NetInfo.parseCarrier(gbk ? (s as NSString).data(using: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))! : Data(s.utf8))
            }
            check("运营商：主来源", car(#"{"ret":"ok","data":{"ip":"192.0.2.1","location":["中国","河北","石家庄","","联通"]}}"#) == "联通" && car(#"{"data":{"location":["美国","","","","example.net"]}}"#) == "example.net")
            check("运营商：备用来源为 GBK 编码", car("\r\n{\"addr\":\"河北省石家庄市 中国电信\",\"err\":\"\"}\r\n", true) == "电信")
            check("运营商：读不懂时为空", car("<html>").isEmpty && car("{}").isEmpty && car(#"{"data":{"location":["中国"]}}"#).isEmpty && car(#"{"addr":"河北省"}"#).isEmpty)
            typealias K = NetInfo.Leak
            func leak(_ exit: String?, _ direct: Bool = true) -> K { NetInfo.judgeLeak(own: ["2001:db8:1:2::a", ""], exit: exit, direct: { direct }) }
            check("IPv6 泄露：出口与本机同网段才算", leak("2001:db8:1:2:ffff::9") == .leak && leak("2001:db8:1:3::a") == .safe)
            check("IPv6 泄露：没连通时，直连能通才算被拦下", leak(nil) == .safe && leak(nil, false) == .unknown && leak("oops") == .unknown)
            func lk(_ l: K, _ on: Bool = true, tun: Bool = true) -> Light { var n = NetInfo(); n.iface = "en0"; n.v6Local = "2001:db8::1"; n.leak = l; return Check.ipv6(n, V2rayN.Settings(tun: tun, ipv6: on)).light }
            check("有 IPv6：实测没泄露才绿，没结论为黄，泄露为红", lk(.safe) == .green && lk(.unknown) == .yellow && lk(.leak) == .red && lk(.tunOff, tun: false) == .yellow && lk(.safe, tun: false) == .yellow)
            check("有 IPv6：设置不对一律为红", [K.safe, .unknown, .leak, .tunOff].allSatisfy { lk($0, false) == .red })
            func tn(_ run: Bool, _ on: Bool?) -> Light { Check.tun(running: run, on.map { V2rayN.Settings(tun: $0) }).light }
            check("Tun 灯：没运行、没开都为红，开了为绿", tn(false, true) == .red && tn(false, nil) == .red && tn(true, false) == .red && tn(true, true) == .green && tn(true, nil) == .none)
            check("延迟图纵轴：80 及以下在底端，250 在正中，800 及以上在顶端", [0, 80, 165, 250, 525, 800, 5000].map(Spark.delayHeight) == [0, 0, 0.25, 0.5, 0.75, 1, 1])
            let marks = Spark.points(["ok", "fail", "local_down", "partial"].map { var s = Sample(); s.status = $0; if $0 == "ok" { s.delayMs = 90 }; return s }, \.delayMs, in: .last24h(Date().addingTimeInterval(60)))
            check("折线图：线路问题画红线，本机断网留空", marks.map(\.isBad) == [false, true, false, true] && marks.map { $0.value == nil } == [false, true, true, true])
            let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12, minute: 5))!
            func lb(_ v: Double?, _ st: String, _ unit: String = "ms", _ ago: Double = 0) -> String { Spark.label(.init(time: noon.addingTimeInterval(-ago), value: v, status: st), unit: unit, now: noon) }
            check("悬停提示文字", lb(917.4, "ok") == "12:05  917 ms" && lb(35.25, "ok", "Mbps", 86400).hasPrefix("03-09 12:05  35.") && lb(nil, "fail") == "12:05  断连" && lb(nil, "local_down") == "12:05  本机断网" && lb(nil, "partial") == "12:05  没测到")
            let dots = [0.0, 1, 30].map { Spark.Point(time: noon.addingTimeInterval($0 * 60), value: $0) }
            func near(_ min: Double) -> Double? { Spark.nearest(dots, noon.addingTimeInterval(min * 60), within: 150)?.value }
            check("悬停取最近的点，太远算没有记录", near(-1) == 0 && near(0.8) == 1 && near(3) == 1 && near(10) == nil && near(31) == 30)
            func tip(_ min: Double, _ only: Bool) -> String { Spark.tip(dots, at: noon.addingTimeInterval(min * 60), gap: 150, unit: "ms", timeOnly: only, now: noon.addingTimeInterval(1800)) }
            check("主窗口悬停显示时间和数值，悬浮窗只显示时间", tip(0, false) == "12:05  0 ms" && tip(10, false) == "12:15  没有记录" && tip(600, false) == "22:05" && tip(0, true) == "12:05" && tip(600, true) == "22:05")
            func ver(_ s: String) -> String? { Updater.version(URL(string: "https://github.com/a/b/releases" + s)!) }
            check("从跳转地址取版本号", ver("/tag/v1.26") == "1.26" && ver("/tag/2.0.1") == "2.0.1" && ver("") == nil && ver("/latest") == nil && ver("/tag/nightly") == nil)
            check("版本比较", Updater.isNewer("1.10", than: "1.9") && Updater.isNewer("2", than: "1.99") && Updater.isNewer("1.26.1", than: "1.26") && !Updater.isNewer("1.26", than: "1.26.0") && !Updater.isNewer("1.25", than: "1.26") && !Updater.isNewer("1.26", than: ""))
            // 检查更新的结果，用假的网址和版本（测试程序自己没有版本号，认不出就不算新）
            let up = Updater.shared
            func tag(_ t: String) -> URL { URL(string: "https://github.com/a/b/releases" + t)! }
            check("检查用的网址绕过缓存", Updater.fresh().absoluteString.contains("releases/latest?t=") && Updater.interval == 3600)
            check("还没检查", up.summary == "还没有检查")
            up.fetch = { nil }; await up.check(); check("连不上时说明", up.outcome == .failed && up.summary.hasPrefix("连不上 GitHub"))
            up.fetch = { tag("") }; await up.check(); check("没有新版时说明", up.outcome == .ok && up.latest == nil && up.summary.hasPrefix("已是最新"))
            up.latest = "9.9"; up.fetch = { nil }; await up.check(); check("检查失败不撤掉已有的新版提示", up.latest == "9.9")
            nonisolated(unsafe) var hits = 0
            up.fetch = { hits += 1; try? await Task.sleep(for: .seconds(0.3)); return tag("") }
            async let one: Void = up.check(); async let two: Void = up.check(); _ = await (one, two)
            check("同时点两次只查一次，都等到结果", hits == 1 && !up.checking && up.latest == nil)
            let nw = MenuBar.items(status: nil, delay: nil, mbps: nil, lights: [], isp: "", showDelay: false, showSpeed: false, showISP: false, update: true)
            check("状态栏 NEW，其他项全关也显示", nw.map(\.top) == ["NEW"] && nw[0].highlight)
            check("主窗口延迟图样式，默认 24 小时", MainChart(stored: "") == .day24 && MainChart(stored: "today") == .today && MainChart.allCases.count == 2)
            let cl = Clarity.allCases
            check("透明度五档，默认同以前，越往后越透", cl.count == 5 && Clarity.standard.blur == 0.7 && zip(cl, cl.dropFirst()).allSatisfy { $0.blur >= $1.blur } && cl.map(\.name).first == "不透明" && Clarity(stored: 0) == .medium && Clarity(stored: 5) == .highest)
            // v2rayN 刚打开：设置里 TUN 开着，但虚拟网卡还没建立（用一个本机不会有的网段模拟）
            func cfg(_ on: Bool) -> V2rayN.Settings? { V2rayN.settings(Data("{\"TunModeItem\":{\"EnableTun\":\(on),\"EnableIPv6Address\":false,\"IPv4Address\":\"203.0.113.1/30\"}}".utf8)) }
            check("设置里开着但 TUN 没启动，为红", cfg(true)?.tunWanted == true && cfg(true)?.tun == false && Check.tun(running: true, cfg(true)) == Check(light: .red, detail: "v2rayN 正在运行，但 Tun 模式还没有启动") && Check.tun(running: true, cfg(false)).detail.hasSuffix("没有开启"))
            func sub(_ ip: String, _ c: String) -> Bool { var a = in_addr(); inet_pton(AF_INET, ip, &a); return V2rayN.inSubnet(a, c) }
            check("TUN 网段判断", sub("172.18.0.2", V2rayN.defaultTunAddress) && !sub("172.18.0.5", V2rayN.defaultTunAddress) && !sub("100.64.0.1", V2rayN.defaultTunAddress) && sub("10.1.2.3", "10.1.0.1/16") && !sub("1.1.1.1", "oops"))
            check("网络灯", [NetStatus.Link.unknown, .noInterface, .unreachable, .online].map { Check.network($0).light } == [.none, .red, .red, .green])
        case "link":
            nonisolated(unsafe) var calls = 0, answer: @Sendable (Int) -> Double? = { _ in 10 }
            Net.localCheck = { _ in calls += 1; return answer(calls) }
            let s = NetStatus.shared
            func probe(_ f: @escaping @Sendable (Int) -> Double?) async -> NetStatus.Link { await wait(0.1); calls = 0; answer = f; await s.probeLink(); await wait(1.5); return s.link }
            await wait(1); let up = await probe { _ in 10 }; check("网络正常", up == .online)
            let once = await probe { $0 == 1 ? nil : 10 }; check("只失败一次不算断网", once == .online && calls >= 2)
            let down = await probe { _ in nil }; check("连续不通为断网", down == .unreachable && s.networkCheck.light == .red)
            let back = await probe { _ in 10 }; check("恢复后变绿", back == .online && s.networkCheck.light == .green)
            let names = Check.all(Monitor.shared, s, nil); check("五个灯的顺序和短名", names.map(\.short) == ["Tun", "IPv6", "网络", "延迟", "良率"] && names.map(\.short) == MenuBar.lights.map(\.name))
            Monitor.shared.shutdown()
        case "minute":        // 用真实的定时器，最多等一分钟
            let m = Monitor(), born = Date(); XrayCore.override = URL(fileURLWithPath: "/nonexistent/core")
            check("启动后不立刻测，等整分钟", m.nextRun == Monitor.nextMinute(born) || m.nextRun!.timeIntervalSince(born) <= 60)
            while rows().isEmpty, Date().timeIntervalSince(born) < 70 { await wait(0.1) }
            let t = m.history[m.nodes[0].id]?.last?.time.timeIntervalSince1970 ?? 1
            check("整分钟准时开始", t.truncatingRemainder(dividingBy: 60) < 0.3 && rows().allSatisfy { $0[0].contains(":00+") || $0[0].contains(":00-") || $0[0].hasSuffix(":00Z") }, String(format: "晚 %.0f 毫秒", t.truncatingRemainder(dividingBy: 60) * 1000))
            while m.busy { await wait(0.05) }
            m.nextRun = Date().addingTimeInterval(-30); m.tick(); check("错过整分钟时等下一个", !m.busy && m.nextRun! > Date())
            m.nextRun = Date().addingTimeInterval(1); m.shutdown(); await wait(1.8); check("退出后不再开始新一轮", !m.busy && caf == 0)
        case "missing":
            XrayCore.override = URL(fileURLWithPath: "/nonexistent/core")
            let m = Monitor(); await round(m)
            let r = rows(), d = Stats.lastDays(1), s = try! Stats.load(from: d.0, to: d.1).nodes
            check("没找到核心：说明原因，不启动", XrayCore.binary == nil && XrayCore.version().isEmpty && r.allSatisfy { $0[13] == XrayCore.missing } && NetStatus.shared.coreMissing)
            check("没找到核心时添加节点也说明原因", await !m.add("vless://11111111-2222-3333-4444-555555555555@c.example.com:443?security=tls") && m.notice == XrayCore.missing)
            XrayCore.override = nil; let auto = XrayCore.binary
            check("自动找到本机 v2rayN 的核心", auto?.path.contains("v2rayN") == true && !XrayCore.version().isEmpty, "\(auto?.lastPathComponent ?? "") \(XrayCore.version())")
            await wait(3.5); check("装好后几秒内横幅消失", !NetStatus.shared.coreMissing)
            check("程序自身出错不算断连", r.count == 2 && r.allSatisfy { $0[4] == "app_error" } && s.allSatisfy { $0.drops == 0 && $0.tests == 0 })
            m.shutdown()
        case "orphan":
            let m = Monitor()
            m.nextRun = Date(); m.tick(); while cores == 0 { await wait(0.003) }
            m.setAll(false); while m.busy { await wait(0.05) }; await wait(0.3)
            check("核心启动途中停止，不残留", cores == 0 && rows().isEmpty, "\(cores)")
            m.setAll(true); m.nextRun = Date(); while m.busy { await wait(0.01) }; m.tick(); while cores == 0 { await wait(0.003) }
            m.shutdown(); await wait(0.5); check("核心启动途中退出，不残留", cores == 0, "\(cores)")
            // 模拟上次崩溃：只结束从标准输入读配置的，v2rayN 那种从文件读配置的不动
            let cfg = FileManager.default.temporaryDirectory.appendingPathComponent("pm-\(UUID().uuidString).json"); defer { try? FileManager.default.removeItem(at: cfg) }
            let conf = try! VlessLink(m.nodes[0].link).xrayConfig(socksPort: Net.freePort()!, interface: "en0"); try! conf.write(to: cfg)
            func run(_ a: [String]) -> (Process, Pipe) { let p = Process(), i = Pipe(); p.executableURL = XrayCore.override; p.arguments = a; p.standardInput = i; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try! p.run(); return (p, i) }
            let mine = run(["run", "-c", "stdin:"]), other = run(["run", "-c", cfg.path]); await wait(0.8)
            check("读到进程参数", Files.arguments(mine.0.processIdentifier) == ["run", "-c", "stdin:"] && Files.arguments(other.0.processIdentifier) == ["run", "-c", cfg.path])
            try! "\(mine.0.processIdentifier)\n\(other.0.processIdentifier)".write(to: Files.pids, atomically: true, encoding: .utf8)
            Files.reapOrphans(); await wait(0.8)
            check("清理遗留进程，不误伤 v2rayN 的核心", !mine.0.isRunning && other.0.isRunning)
            other.0.terminate(); other.0.waitUntilExit()
        case "toggle":
            let m = Monitor(), id = m.nodes[0].id, name = m.nodes[0].name
            m.nextRun = Date(); m.tick(); while cores < 2 { await wait(0.01) }; await wait(0.2)
            m.set(id, false); m.set(id, true); while m.busy { await wait(0.05) }
            check("测量途中关了再开，丢弃该节点这一轮", rows().count == 1 && rows()[0][1] != name)
            m.shutdown()
        case "localdrop":     // 节点连不上（端口错误），同时模拟本地网络状态
            let m = Monitor(); m.nodes = [Node(name: "bad", link: "vless://11111111-2222-3333-4444-555555555555@127.0.0.1:1?type=tcp", enabled: true)]
            nonisolated(unsafe) var calls = 0
            Net.localCheck = { _ in calls += 1; return calls == 1 ? 10 : nil }
            await round(m); check("测量途中本机断网，记为 local_down", rows().last?[4] == "local_down", rows().last?[13] ?? "")
            Net.localCheck = { _ in 10 }
            await round(m); check("本地正常而节点不通，记为断连", rows().last?[4] == "fail", rows().last?[13] ?? "")
            m.shutdown()
        case "cadence":       // 真实节点，1 MB
            UserDefaults.standard.setVolatileDomain(["sizeMB": 1], forName: UserDefaults.argumentDomain)
            let m = Monitor(); m.nodes.removeLast()
            Net.localCheck = { _ in nil }; let real = Net.primaryInterface(); check("有可用网卡", real != nil)
            Net.localCheck = { _ in 10 }
            UserDefaults.standard.removeObject(forKey: "autoSpeed"); defer { UserDefaults.standard.removeObject(forKey: "autoSpeed") }
            check("没设置过就是关闭测速", !Monitor.savedAutoSpeed && !m.autoSpeed)
            await round(m); check("关闭时只测延迟", rows().count == 1 && rows()[0][9].isEmpty && !rows()[0][13].contains("测速"))
            m.autoSpeed = true; check("开关会记住", Monitor.savedAutoSpeed)
            for _ in 0..<32 { await round(m) }
            let at = rows().enumerated().filter { !$0.element[9].isEmpty }.map { $0.offset + 1 }
            check("打开后下一轮就测，之后每 30 轮一次", at == [2, 32] && rows().count == 33, "\(at)")
            m.autoSpeed = false; for _ in 0..<2 { await round(m) }; check("再关闭就不测", rows().suffix(2).allSatisfy { $0[9].isEmpty })
            check("日志记下运营商和 Xray 版本", rows().allSatisfy { $0.count == 17 && !$0[16].isEmpty } && !rows().last![14].isEmpty, rows().last!.suffix(3).joined(separator: " / "))
            check("延迟都有值", rows().allSatisfy { !$0[8].isEmpty })
            m.shutdown()
        default: bad = true }
        await wait(0.3); check("结束后无残留进程", cores == 0 && caf == 0)
        exit(bad ? 1 : 0)
    }
}
