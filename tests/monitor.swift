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
        XrayCore.binary = URL(fileURLWithPath: CommandLine.arguments[1])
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
            check("初次安装没有节点，也不监控", m.nodes.isEmpty && m.shownNode == nil && m.normalCount == 0 && caf == 0 && cores == 0)
            m.shutdown()
        case "home":
            let m = Monitor(); m.nodes.append(Node(name: "bad", link: "vless://11111111-2222-3333-4444-555555555555@127.0.0.1:1?type=tcp", enabled: true))
            check("首轮前正常数为 0", m.normalCount == 0 && m.measuredCount == 0 && m.active.count == 3)
            m.shownID = m.nodes[1].id
            await round(m); check("正常 2 / 监控 3", m.normalCount == 2 && m.measuredCount == 3)
            check("展示所选线路", m.shownNode?.id == m.nodes[1].id)
            m.set(m.nodes[1].id, false); check("所选线路停止后换成仍在监控的", m.shownNode?.id == m.nodes[0].id && m.normalCount == 1)
            m.shutdown(); UserDefaults.standard.removeObject(forKey: "shownNode")
            func t(_ s: String?, _ d: Double?, _ v: Double?, _ x: NetInfo.V6, _ a: Bool, _ b: Bool, _ c: Bool) -> String { MenuBar.title(status: s, delay: d, mbps: v, v6: x, showDelay: a, showSpeed: b, showV6: c) }
            check("状态栏文字", t("ok", 97.6, 21.4, .online, true, true, true) == "98ms ↓21Mbps IPv6 ✓" && t("fail", nil, 7.34, .addressOnly, true, true, true) == "断连 ↓7.3Mbps IPv6 ✗"
                && t(nil, nil, nil, .none, true, false, false) == "–ms" && t("ok", 1, 1, .online, false, false, false) == "")
            check("IP 解析", NetInfo.parseIP("fl=1\nip=1.2.3.4\nts=1", v6: false) == "1.2.3.4" && NetInfo.parseIP("240e:1::5\n", v6: true) == "240e:1::5" && NetInfo.parseIP("<html>", v6: false) == nil)
            check("公网 IPv6 判断", NetInfo.isGlobalV6("240e:3b7::1") && !NetInfo.isGlobalV6("fe80::1") && !NetInfo.isGlobalV6("fd00::1") && !NetInfo.isGlobalV6("2::1"))
            let n = NetInfo.load(), aaaa = Net.resolve("ipv6.ddnspod.com", iface: n.iface, v6: true)
            check("本机网络信息", !n.v4Local.isEmpty && !n.v4Public.isEmpty && n.mac.count == 17 && n.hardwareMac.count == 17, "\(n.kind) IPv6=\(n.ipv6)")
            check("AAAA 查询", aaaa.map { NetInfo.parseIP($0, v6: true) != nil } ?? false, aaaa ?? "")
        case "missing":
            XrayCore.binary = URL(fileURLWithPath: "/nonexistent/core")
            let m = Monitor(); await round(m)
            let r = rows(), d = Stats.lastDays(1), s = try! Stats.load(from: d.0, to: d.1)
            check("程序自身出错不算断连", r.count == 2 && r.allSatisfy { $0[4] == "app_error" } && s.allSatisfy { $0.drops == 0 && $0.tests == 0 })
            m.shutdown()
        case "orphan":
            let m = Monitor()
            m.nextRun = Date(); m.tick(); while cores == 0 { await wait(0.003) }
            m.setAll(false); while m.busy { await wait(0.05) }; await wait(0.3)
            check("核心启动途中停止，不残留", cores == 0 && rows().isEmpty, "\(cores)")
            m.setAll(true); m.nextRun = Date(); while m.busy { await wait(0.01) }; m.tick(); while cores == 0 { await wait(0.003) }
            m.shutdown(); await wait(0.5); check("核心启动途中退出，不残留", cores == 0, "\(cores)")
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
            for _ in 0..<22 { await round(m) }
            let at = rows().enumerated().filter { !$0.element[9].isEmpty }.map { $0.offset + 1 }
            check("22 轮里只在第 1、21 轮测速", at == [1, 21] && rows().count == 22, "\(at)")
            check("延迟都有值", rows().allSatisfy { !$0[8].isEmpty })
            m.shutdown()
        default: bad = true }
        await wait(0.3); check("结束后无残留进程", cores == 0 && caf == 0)
        exit(bad ? 1 : 0)
    }
}
