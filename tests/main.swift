// 用法：./test [core路径 nodes.json]   不带参数只测纯逻辑，不联网、不需要 Xray；带参数时还会做真实联网测量
import Foundation
signal(SIGPIPE, SIG_IGN)
let online = CommandLine.arguments.count > 2
if online { XrayCore.override = URL(fileURLWithPath: CommandLine.arguments[1]) }
var bad = 0
func check(_ n: String, _ ok: Bool, _ x: String = "") { print(ok ? "PASS" : "FAIL", n, x); if !ok { bad += 1 } }
func err(_ l: String) -> String? { do { try XrayCore.validate(l); return nil } catch { return error.localizedDescription } }
let u = "11111111-2222-3333-4444-555555555555"
let v = try VlessLink("vless://\(u)@a.example.com:443?security=tls&sni=b.example.com&alpn=h2%2Chttp%2F1.1#%E4%B8%9C%E4%BA%AC")
check("解析", v.name == "东京" && v.port == 443 && v.q["alpn"] == "h2,http/1.1" && v.id == u)
check("未转义备注", (try? VlessLink("vless://\(u)@a.com:1?type=tcp#我的 节点").name) == "我的 节点")
if online {
for (n, l) in [("raw+tls+vision", "?type=tcp&security=tls&flow=xtls-rprx-vision&fp=chrome&alpn=http%2F1.1"),
               ("ws", "?type=ws&security=tls&path=%2Fa&host=x.com"), ("grpc", "?type=grpc&security=tls&serviceName=s"),
               ("xhttp", "?type=xhttp&security=tls&path=%2Fa"),
               ("reality", "?type=tcp&security=reality&pbk=" + "jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0" + "&sid=ab&sni=x.com&fp=chrome")] {
    let e = err("vless://\(u)@a.com:443\(l)"); check("Xray 接受 " + n, e == nil, e ?? "")
}
for l in ["vmess://abc", "vless://@a.com:443", "vless://\(u)@a.com", "vless://\(u)@a.com:443?type=kcpx", "vless://\(u)@a.com:443?security=reality&pbk=bad"] {
    let e = err(l); check("拒绝坏链接", e != nil, e ?? "")
}
}
func config(_ l: String) -> [String: Any]? {
    guard let d = try? VlessLink("vless://\(u)@a.com:443\(l)").xrayConfig(socksPort: 1, interface: "en9"), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    return (o["outbounds"] as? [[String: Any]])?.first?["streamSettings"] as? [String: Any]
}
func settings(_ legacy: Bool) -> [String: Any]? {
    guard let d = try? VlessLink("vless://\(u)@a.com:443?flow=xtls-rprx-vision").xrayConfig(socksPort: 1, interface: "en9", legacy: legacy), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    return (o["outbounds"] as? [[String: Any]])?.first?["settings"] as? [String: Any]
}
let flat = settings(false), nest = (settings(true)?["vnext"] as? [[String: Any]])?.first, nu = (nest?["users"] as? [[String: Any]])?.first
check("生成配置：新写法平铺，不含 vnext", flat?["address"] as? String == "a.com" && flat?["port"] as? Int == 443 && flat?["id"] as? String == u && flat?["flow"] as? String == "xtls-rprx-vision" && flat?["vnext"] == nil)
check("生成配置：旧写法用 vnext", nest?["address"] as? String == "a.com" && nu?["id"] as? String == u && nu?["flow"] as? String == "xtls-rprx-vision" && settings(true)?["address"] == nil)
check("生成配置：绑定网卡", (config("?type=ws&security=tls&path=%2Fa&host=x.com")?["sockopt"] as? [String: Any])?["interface"] as? String == "en9")
check("生成配置：拒绝不支持的传输和加密", config("?type=kcpx") == nil && config("?security=what") == nil && (try? VlessLink("vmess://abc")) == nil && (try? VlessLink("vless://\(u)@a.com")) == nil)
var q = Sample(); q.node = "a,\"b"; check("CSV 转义", q.csv.contains("\"a,\"\"b\""))
check("CSV 列数", Sample.header.split(separator: ",").count == 17 && Stats.fields(Substring(q.csv)).count == 17)
check("Xray 版本解析", XrayCore.parseVersion("Xray 26.11.9 (Xray, Penetrates Everything.) 676eaf6\nA unified") == "26.11.9" && XrayCore.parseVersion("oops").isEmpty)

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
    let r = try Stats.load(from: p.0, to: p.1, dir: d).nodes
    let s = r.first
    check("统计：节点名和 7 天边界", r.count == 1 && s?.node == "a,\"b" && s?.tests == 11, "\(s?.tests ?? -1)")
    check("统计：平均值", s?.avgDelay == 200 && s?.avgSpeed == 40)
    check("统计：测速次数不含未测速的轮次", s?.speedTests == 4, "\(s?.speedTests ?? -1)")
    check("统计：断连", s?.drops == 3 && s?.downTests == 4 && s?.localDown == 3, "\(s?.drops ?? -1)")
    check("统计：单日与空区间", try Stats.load(from: day, to: day, dir: d).nodes.first?.tests == 1
        && Stats.load(from: day.addingTimeInterval(864000), to: day.addingTimeInterval(964000), dir: d).nodes.isEmpty)
    // 30 天 × 每分钟的耗时
    try file(1, (0..<43200).map { ($0, "ok", 100, 50) })
    let t0 = Date(), n = try Stats.load(from: day.addingTimeInterval(86400), to: day.addingTimeInterval(86400), dir: d).nodes.first?.tests
    check("统计：4.3 万行", n == 43200, String(format: "%.2f 秒（未优化编译）", Date().timeIntervalSince(t0)))
}

// 统计：分时段、同时断连、分位数、覆盖率、新旧日志混合
do {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("pm-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: d) }
    let day = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10))!
    func at(_ min: Int) -> Date { day.addingTimeInterval(Double(min) * 60) }
    func row(_ min: Int, _ n: String, _ st: String, _ ms: Double? = nil) -> Sample {
        var s = Sample(); s.time = at(min); s.node = n; s.server = ["甲": "h:1", "乙": "h:2"][n] ?? "h:3"; s.status = st; s.delayMs = ms; if st == "fail" { s.error = "延迟：超时" }; return s
    }
    // 22 点起 10 轮：甲断第 0–3 轮，乙断第 2–4 轮（第 5 轮乙本机断网）；丙只在第 0 轮有结果
    var rows: [Sample] = [], b = 22 * 60
    for i in 0..<10 {
        rows.append(row(b + i, "甲", i < 4 ? "fail" : "ok", i < 4 ? nil : Double(i) * 100))
        rows.append(row(b + i, "乙", (2...4).contains(i) ? "fail" : i == 5 ? "local_down" : "ok", (2...5).contains(i) ? nil : 50))
    }
    rows.append(row(b, "丙", "ok", 10)); rows.sort { $0.time < $1.time }
    b += 19   // 甲在 22:19 又有一条，中间空了 9 分钟
    rows.append(row(b, "甲", "ok", 1000))
    let u = d.appendingPathComponent("proxy-2026-03-10.csv")
    // 前一半按旧版 14 列写，再升级表头，后一半按新版写
    let old = rows.prefix(10).map { $0.csv.components(separatedBy: ",").dropLast(3).joined(separator: ",") + "\n" }.joined()
    try ("\u{FEFF}" + Sample.oldHeader + "\n" + old).write(to: u, atomically: true, encoding: .utf8)
    try Files.upgradeHeader(u); try Files.upgradeHeader(u)
    let up = try String(contentsOf: u, encoding: .utf8)
    check("升级表头：只换第一行，重复执行无影响", up == "\u{FEFF}" + Sample.header + "\n" + old)
    try (up + rows.dropFirst(10).map { $0.csv + "\n" }.joined()).write(to: u, atomically: true, encoding: .utf8)
    let ns = [Node(name: "甲", link: "vless://\(UUID())@h:1"), Node(name: "乙", link: "vless://\(UUID())@h:2")]
    let r = try Stats.load(from: day, to: day, dir: d, nodes: ns, now: at(b + 1)), a = r.nodes[0], y = r.nodes[1]
    check("新旧两种行都读到", r.nodes.map(\.node) == ["甲", "乙", "丙"] && r.nodes.map(\.tests) == [11, 9, 1], "\(r.nodes.map(\.tests))")
    check("分时段断连", a.hours[22] == .init(tests: 11, down: 4) && y.hours[22] == .init(tests: 9, down: 3) && a.hours[21].rate == nil && a.hours.map(\.tests).reduce(0, +) == 11)
    let p = r.pairs.first { Set([$0.a, $0.b]) == ["h:1", "h:2"] }
    check("同时断连：任一 5 轮，同时 2 轮", p?.either == 5 && p?.both == 2 && r.pairs.first?.id == p?.id, "\(String(describing: p))")
    check("同时断连：只有一轮共同结果", r.pairs.first { $0.id != p?.id }?.either == 1 && r.pairs.count == 2)
    check("中位数和 P95", a.medianDelay == 700 && a.p95Delay == 1000 && Stats.percentile([], 0.5) == nil && Stats.percentile((1...100).map(Double.init), 0.95) == 95 && Stats.percentile([7], 0.95) == 7)
    check("覆盖率：中间空 9 分钟", a.minutes == 11 && a.spanMinutes == 20, "\(a.minutes)/\(a.spanMinutes)")
    check("覆盖率：停测后继续算到现在，已删除的线路不算", y.minutes == 10 && y.spanMinutes == 21 && r.nodes[2].coverage == 1, "\(y.minutes)/\(y.spanMinutes)")
    let past = try Stats.load(from: day, to: day, dir: d, nodes: ns, now: at(5 * 1440)).nodes[0]
    check("覆盖率：选过去的日期，算到那天结束", (120...121).contains(past.spanMinutes), "\(past.spanMinutes)")
}

// 节点只按地址和端口区分
do {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("pm-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: d) }
    let day = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10))!
    var out = "\u{FEFF}" + Sample.header + "\n"
    func add(_ min: Int, _ n: String, _ server: String, _ st: String, _ ms: Double? = nil) {
        var s = Sample(); s.time = day.addingTimeInterval(Double(min) * 60); s.node = n; s.server = server; s.status = st; s.delayMs = ms; if st == "fail" { s.error = "延迟：超时" }; out += s.csv + "\n"
    }
    add(0, "旧名", "Host.com:443", "ok", 100); add(1, "新名", "host.com:443", "ok", 200)
    add(1, "新名", "host.com:8443", "ok", 7)                                            // 名称相同、端口不同
    for i in 2...4 { add(i, "新名", "host.com:443", "fail"); add(i, "重复", "host.com:443", i == 3 ? "ok" : "fail", i == 3 ? 300 : nil) }
    try out.write(to: d.appendingPathComponent("proxy-2026-03-10.csv"), atomically: true, encoding: .utf8)
    let ns = [Node(name: "现名", link: "vless://\(UUID())@HOST.com:443")]
    let r = try Stats.load(from: day, to: day, dir: d, nodes: ns), a = r.nodes[0]
    check("改名、换 ID、大小写不同，都是同一个节点", r.nodes.map(\.node) == ["现名", "新名"] && a.avgDelay == 200, "\(r.nodes.map(\.node))")
    check("重复节点一轮只算一条，能连通的优先", a.tests == 5 && a.downTests == 2 && a.drops == 2, "\(a.tests) \(a.downTests) \(a.drops)")
    let gone = try Stats.load(from: day, to: day, dir: d).nodes.first { $0.id == "host.com:443" }
    check("已删除的节点显示最后一次的名称", gone?.node == "新名" || gone?.node == "重复", gone?.node ?? "")
}

// 过去 7 天的分布
do {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("pm-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: d) }
    let today = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 9))!
    // 每天 22:03 一条：前 8 天到今天
    for ago in 0...8 {
        let t = Calendar.current.date(bySettingHour: 22, minute: 3, second: 0, of: Calendar.current.date(byAdding: .day, value: -ago, to: today)!)!
        var s = Sample(); s.time = t; s.node = "甲"; s.server = "H.com:1"
        switch ago { case 1, 2, 3: s.status = "fail"; s.error = "延迟：超时"; case 4: s.delayMs = 250; case 5: s.status = "partial"; s.error = "延迟：超时，备用目标正常"; case 6: s.status = "local_down"; default: s.delayMs = 90 }
        try ("\u{FEFF}" + Sample.header + "\n" + s.csv + "\n").write(to: d.appendingPathComponent("proxy-\(Stats.dayString(t)).csv"), atomically: true, encoding: .utf8)
    }
    let r = Stats.risks([Node(name: "x", link: "vless://\(UUID())@h.com:1"), Node(name: "y", link: "vless://\(UUID())@h.com:2")], now: today, dir: d)
    check("近 7 天分布：不含今天和第 8 天，本机断网不算", r["h.com:1"]?[132] == RiskBin(tests: 6, down: 3, slow: 2), "\(String(describing: r["h.com:1"]?[132]))")
    check("近 7 天分布：其他时段和没有记录的节点为空", r["h.com:1"]?.filter { $0.tests > 0 }.count == 1 && r["h.com:2"] == RiskBin.empty)
}

if online {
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
