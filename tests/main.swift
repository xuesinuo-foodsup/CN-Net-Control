// 用法：./test <core路径> [nodes.json]   带 nodes.json 时会做真实联网测量
import Foundation
signal(SIGPIPE, SIG_IGN)
XrayCore.binary = URL(fileURLWithPath: CommandLine.arguments[1])
var bad = 0
func check(_ n: String, _ ok: Bool, _ x: String = "") { print(ok ? "PASS" : "FAIL", n, x); if !ok { bad += 1 } }
func err(_ l: String) -> String? { do { try XrayCore.validate(l); return nil } catch { return error.localizedDescription } }
let u = "11111111-2222-3333-4444-555555555555"
let v = try VlessLink("vless://\(u)@a.example.com:443?security=tls&sni=b.example.com&alpn=h2%2Chttp%2F1.1#%E4%B8%9C%E4%BA%AC")
check("解析", v.name == "东京" && v.port == 443 && v.q["alpn"] == "h2,http/1.1" && v.id == u)
check("未转义备注", (try? VlessLink("vless://\(u)@a.com:1?type=tcp#我的 节点").name) == "我的 节点")
for (n, l) in [("raw+tls+vision", "?type=tcp&security=tls&flow=xtls-rprx-vision&fp=chrome&alpn=http%2F1.1"),
               ("ws", "?type=ws&security=tls&path=%2Fa&host=x.com"), ("grpc", "?type=grpc&security=tls&serviceName=s"),
               ("xhttp", "?type=xhttp&security=tls&path=%2Fa"),
               ("reality", "?type=tcp&security=reality&pbk=" + "jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0" + "&sid=ab&sni=x.com&fp=chrome")] {
    let e = err("vless://\(u)@a.com:443\(l)"); check("Xray 接受 " + n, e == nil, e ?? "")
}
for l in ["vmess://abc", "vless://@a.com:443", "vless://\(u)@a.com", "vless://\(u)@a.com:443?type=kcpx", "vless://\(u)@a.com:443?security=reality&pbk=bad"] {
    let e = err(l); check("拒绝坏链接", e != nil, e ?? "")
}
var q = Sample(); q.node = "a,\"b"; check("CSV 转义", q.csv.contains("\"a,\"\"b\""))
check("CSV 列数", Sample.header.split(separator: ",").count == 14)

check("测速时机", Probe.needsSpeed(since: 30, tested: true) && !Probe.needsSpeed(since: 29, tested: true) && Probe.needsSpeed(since: 3, tested: false))
let d1 = Probe.parseDelay([["0", "204", "0.4", "1"], ["0", "204", "0.09", "0"]]), d2 = Probe.parseDelay([["28", "000", "6.0", "1"], ["0", "204", "0.38", "1"]])
check("延迟只取复用连接的那次", d1.first == 400 && d1.reused == 90 && d2.first == 380 && d2.reused == nil)
check("VPN 成为主网卡时改用物理网卡", Net.pickInterface(primary: "utun4", online: ["utun4", "en0"]) == "en0"
    && Net.pickInterface(primary: "en7", online: ["en0", "en7"]) == "en7" && Net.pickInterface(primary: nil, online: []) == nil)
check("提示不支持的参数", try VlessLink("vless://\(u)@a.com:443?type=tcp&allowInsecure=1&ech=x&insecure=0").ignored == ["allowInsecure", "ech"])
// 统计
do {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("pm-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: d) }
    let day = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10))!
    func file(_ offset: Int, _ rows: [(Int, String, Double?, Double?)]) throws {
        let base = Calendar.current.date(byAdding: .day, value: offset, to: day)!
        var out = "\u{FEFF}" + Sample.header + "\n"
        for (min, st, ms, sp) in rows {
            var s = Sample(); s.time = base.addingTimeInterval(Double(min) * 60); s.node = "a,\"b"; s.server = "h:1"
            s.status = st; s.delayMs = ms; s.mbps = sp; if st == "ok", sp == nil, ms == 1 { s.delayMs = 200 }; if st == "fail" { s.error = "延迟：超时" }; if st == "old_error" { s.status = "fail"; s.error = "The file doesn’t exist." }; if st == "partial" { s.error = "延迟：超时，备用目标正常" }; out += s.csv + "\n"
        }
        try (out + "2026-03-1").write(to: d.appendingPathComponent("proxy-\(Stats.dayString(base)).csv"), atomically: true, encoding: .utf8)
    }
    try file(-7, [(0, "ok", 999, 999)])
    try file(-6, [(0, "ok", 100, 50), (1, "fail", nil, nil), (2, "fail", nil, nil), (3, "ok", 200, 30),   // 断连 1
                  (4, "fail", nil, 40), (5, "fail", 300, nil),                                           // 只坏一项，不算断连
                  (6, "local_down", nil, nil), (7, "fail", nil, nil), (600, "fail", nil, nil),           // 断连 2、3
                  (601, "ok", 1, nil), (602, "partial", nil, nil),
                  (603, "app_error", nil, nil), (604, "old_error", nil, nil)])                                       // 没轮到测速；备用目标正常，不算断连
    try file(0, [(0, "ok", 200, 40)])
    let p = Stats.lastDays(7, now: day)
    let r = try Stats.load(from: p.0, to: p.1, dir: d)
    let s = r.first
    check("统计：节点名和 7 天边界", r.count == 1 && s?.node == "a,\"b" && s?.tests == 11, "\(s?.tests ?? -1)")
    check("统计：平均值", s?.avgDelay == 200 && s?.avgSpeed == 40)
    check("统计：测速次数不含未测速的轮次", s?.speedTests == 4, "\(s?.speedTests ?? -1)")
    check("统计：断连", s?.drops == 3 && s?.downTests == 4 && s?.localDown == 3, "\(s?.drops ?? -1)")
    check("统计：单日与空区间", try Stats.load(from: day, to: day, dir: d).first?.tests == 1
        && Stats.load(from: day.addingTimeInterval(864000), to: day.addingTimeInterval(964000), dir: d).isEmpty)
    // 30 天 × 每分钟的耗时
    try file(1, (0..<43200).map { _ in (1, "ok", 100, 50) })
    let t0 = Date(), n = try Stats.load(from: day.addingTimeInterval(86400), to: day.addingTimeInterval(86400), dir: d).first?.tests
    check("统计：4.3 万行", n == 43200, String(format: "%.2f 秒（未优化编译）", Date().timeIntervalSince(t0)))
}

if CommandLine.arguments.count > 2 {
    let ns = try JSONDecoder().decode([Node].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let iface = Net.primaryInterface()!
    print("网卡", iface, "本地对照ms", Net.tcpPing("223.5.5.5", 443, iface: iface) ?? -1)
    for n in ns {
        let l = try VlessLink(n.link); check("Xray 接受 " + n.name, err(n.link) == nil)
        let c = try XrayCore(link: n.link, interface: iface); defer { c.stop() }
        var s = Sample(); s.node = n.name; s.server = l.host; s.iface = iface
        s.ip = Net.resolve(l.host, iface: iface) ?? ""; s.tcpMs = Net.tcpPing(s.ip, l.port, iface: iface)
        Probe.delay(&s, port: c.port); Probe.speed(&s, port: c.port, bytes: 5_000_000)
        check("测量 " + n.name, s.status == "ok", s.csv)
        func sh(_ cmd: String) -> String { let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", cmd]; p.standardOutput = o; try! p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); return String(decoding: d, as: UTF8.self) }
        let exit = sh("curl -qs -m 10 -x socks5h://127.0.0.1:\(c.port) https://speed.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|colo)=' | tr '\\n' ' '")
        check("出口就是该节点", exit.contains("ip=\(s.ip) "), exit)
        print("  核心的外连：", sh("lsof -nP -a -p \(c.pid) -iTCP -sTCP:ESTABLISHED | grep ':\(l.port) ' | awk '{print $9}' | sort -u | head -3"))
        // 故障：核心被杀后应报失败而不是给出数字
        c.stop(); usleep(300_000)
        var f = Sample(); Probe.delay(&f, port: c.port); Probe.speed(&f, port: c.port, bytes: 1_000_000)
        check("断开时记为失败", f.status == "fail" && f.mbps == nil && f.delayMs == nil, f.error)
    }
}
exit(bad == 0 ? 0 : 1)
