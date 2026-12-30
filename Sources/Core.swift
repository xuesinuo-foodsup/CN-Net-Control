import AppKit
import SystemConfiguration

struct AppError: LocalizedError { let msg: String; init(_ m: String) { msg = m }; var errorDescription: String? { msg } }

// MARK: - 节点

struct Node: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var link: String
    var enabled = false

    var server: String { (try? VlessLink(link)).map { "\($0.host):\($0.port)" } ?? "" }
    /// 节点的身份：只看地址和端口。改名、换用户 ID、删掉重新导入都还是同一个节点，日志和统计据此接续
    var serverKey: String { Self.key(server) }
    static func key(_ server: String) -> String { server.lowercased() }
}

struct VlessLink {
    let id: String, host: String, port: Int, name: String
    let q: [String: String]

    init(_ raw: String) throws {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.lowercased().hasPrefix("vless://") else { throw AppError("链接必须以 vless:// 开头") }
        // 有些客户端导出的备注没有转义，先单独拆出来
        let parts = s.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let c = URLComponents(string: parts[0]), let u = c.user, !u.isEmpty,
              var h = c.host, !h.isEmpty, let p = c.port, (1...65535).contains(p)
        else { throw AppError("链接格式不对：缺少用户 ID、地址或端口") }
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        id = u; host = h; port = p
        var d: [String: String] = [:]
        for i in c.queryItems ?? [] { d[i.name] = i.value ?? "" }
        q = d
        let n = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : ""
        name = n.isEmpty ? h : n
    }

    private static let known: Set<String> = ["type", "headerType", "path", "host", "serviceName", "mode", "authority", "extra", "security",
                                             "sni", "alpn", "fp", "pbk", "sid", "spx", "encryption", "flow"]
    /// 链接里有值、但本程序不认识的参数（关闭状态的开关不算）
    var ignored: [String] {
        q.filter { !Self.known.contains($0.key) && !["", "0", "false", "none"].contains($0.value.lowercased()) }.keys.sorted()
    }

    /// 除线路名外的全部信息，写法不同但含义相同的归一，用来判断是不是同一条线路
    var key: String {
        var d = q.filter { !$0.value.isEmpty }
        d["type"] = d["type"] == "raw" ? "tcp" : d["type"] ?? "tcp"
        d["encryption"] = d["encryption"] ?? "none"; d["security"] = d["security"] ?? "none"
        if d["headerType"] == "none" { d["headerType"] = nil }
        if d["type"] == "tcp", d["headerType"] == nil { d["host"] = nil; d["path"] = nil }
        if d["security"] != "tls" { d["alpn"] = nil }
        for k in ["insecure", "allowInsecure"] where ["0", "false"].contains(d[k]?.lowercased()) { d[k] = nil }
        for k in ["extra", "fm"] {   // JSON 的空白和字段顺序不影响含义
            if let s = d[k], let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)),
               let j = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .fragmentsAllowed]) { d[k] = String(decoding: j, as: UTF8.self) }
        }
        return "\(id)@\(host.lowercased()):\(port)?" + d.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
    }

    private func v(_ k: String) -> String? { let x = q[k]; return (x ?? "").isEmpty ? nil : x }

    /// 生成只含这个节点的 Xray 配置。所有出站都绑定物理网卡，不经过 v2rayN 的 TUN。
    /// legacy：旧版 Xray 的 VLESS 写法，见 XrayCore.legacy
    func xrayConfig(socksPort: Int, interface: String, legacy: Bool = false) throws -> Data {
        var stream: [String: Any] = [:]
        let type = v("type") ?? "tcp"
        switch type {
        case "tcp", "raw":
            if let t = v("headerType"), t != "none" { throw AppError("暂不支持 TCP 伪装类型：\(t)") }
            stream["network"] = "raw"
        case "ws", "httpupgrade":
            stream["network"] = type
            var o: [String: Any] = ["path": v("path") ?? "/"]
            if let h = v("host") { o["host"] = h }
            stream[type == "ws" ? "wsSettings" : "httpupgradeSettings"] = o
        case "grpc":
            stream["network"] = "grpc"
            var o: [String: Any] = ["serviceName": v("serviceName") ?? "", "multiMode": v("mode") == "multi"]
            if let a = v("authority") { o["authority"] = a }
            stream["grpcSettings"] = o
        case "xhttp", "splithttp":
            stream["network"] = "xhttp"
            var o: [String: Any] = ["path": v("path") ?? "/", "mode": v("mode") ?? "auto"]
            if let h = v("host") { o["host"] = h }
            if let e = v("extra"), let j = try? JSONSerialization.jsonObject(with: Data(e.utf8)) { o["extra"] = j }
            stream["xhttpSettings"] = o
        default: throw AppError("暂不支持的传输方式：\(type)")
        }
        let sec = v("security") ?? "none"
        stream["security"] = sec
        switch sec {
        case "none": break
        case "tls":
            var t: [String: Any] = ["serverName": v("sni") ?? v("host") ?? host]
            if let a = v("alpn") { t["alpn"] = a.split(separator: ",").map(String.init) }
            if let f = v("fp") { t["fingerprint"] = f }
            stream["tlsSettings"] = t
        case "reality":
            stream["realitySettings"] = ["serverName": v("sni") ?? host, "fingerprint": v("fp") ?? "chrome",
                                         "publicKey": v("pbk") ?? "", "shortId": v("sid") ?? "",
                                         "spiderX": v("spx") ?? ""] as [String: Any]
        default: throw AppError("暂不支持的加密方式：\(sec)")
        }
        stream["sockopt"] = ["interface": interface, "domainStrategy": "UseIPv4"]
        var user: [String: Any] = ["id": id, "encryption": v("encryption") ?? "none"]
        if let f = v("flow") { user["flow"] = f }
        let settings: [String: Any] = legacy ? ["vnext": [["address": host, "port": port, "users": [user]] as [String: Any]]]
            : user.merging(["address": host, "port": port]) { a, _ in a }

        let cfg: [String: Any] = [
            "log": ["loglevel": "none", "access": "none"],
            "dns": ["servers": Net.dnsServers, "queryStrategy": "UseIPv4", "tag": "dns-in"] as [String: Any],
            "inbounds": [["tag": "in", "listen": "127.0.0.1", "port": socksPort, "protocol": "socks",
                          "settings": ["udp": false]] as [String: Any]],
            "outbounds": [
                ["tag": "proxy", "protocol": "vless", "settings": settings, "streamSettings": stream] as [String: Any],
                ["tag": "direct", "protocol": "freedom",
                 "streamSettings": ["sockopt": ["interface": interface]]] as [String: Any],
            ],
            "routing": ["rules": [["type": "field", "inboundTag": ["dns-in"], "outboundTag": "direct"] as [String: Any]]],
        ]
        return try JSONSerialization.data(withJSONObject: cfg)
    }
}

// MARK: - 直连网络工具（全部绑定物理网卡）

enum Net {
    static let dnsServers = ["119.29.29.29", "223.5.5.5", "1.1.1.1"]

    /// 当前使用的物理网卡。v2rayN 的 TUN 不会成为主网卡，但其他 VPN 会，这时改选系统网络顺序里第一块联网的物理网卡
    static func primaryInterface() -> String? {
        guard let s = SCDynamicStoreCreate(nil, "ProxyMonitor" as CFString, nil, nil) else { return nil }
        func value(_ k: String) -> [String: Any]? { SCDynamicStoreCopyValue(s, k as CFString) as? [String: Any] }
        let order = value("Setup:/Network/Global/IPv4")?["ServiceOrder"] as? [String] ?? []
        let online = order.compactMap { id -> String? in
            guard let d = value("State:/Network/Service/\(id)/IPv4"), d["Router"] != nil else { return nil }
            return d["InterfaceName"] as? String
        }
        return pickInterface(primary: value("State:/Network/Global/IPv4")?["PrimaryInterface"] as? String, online: online)
    }
    static func pickInterface(primary: String?, online: [String]) -> String? {
        if let p = primary, p.hasPrefix("en") { return p }
        return online.first { $0.hasPrefix("en") } ?? primary
    }

    /// 本地网络对照：能否直连国内公共 DNS。写成变量是为了测试时模拟断网
    nonisolated(unsafe) static var localCheck: @Sendable (String) -> Double? = { iface in
        tcpPing("223.5.5.5", 443, iface: iface) ?? tcpPing("119.29.29.29", 80, iface: iface)
    }

    static func freePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return nil }
        defer { close(fd) }
        var a = addr("127.0.0.1", 0)!
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp -> Int? in
                guard bind(fd, sp, len) == 0, getsockname(fd, sp, &len) == 0 else { return nil }
                return Int(UInt16(bigEndian: p.pointee.sin_port))
            }
        }
    }

    static func addr(_ ip: String, _ port: Int) -> sockaddr_in? {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = UInt16(port).bigEndian
        return inet_pton(AF_INET, ip, &a.sin_addr) == 1 ? a : nil
    }

    private static func openSocket(_ type: Int32, _ iface: String?) -> Int32? {
        let fd = socket(AF_INET, type, 0); guard fd >= 0 else { return nil }
        if let iface {
            var idx = if_nametoindex(iface)
            guard idx != 0, setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, 4) == 0 else { close(fd); return nil }
        }
        return fd
    }

    private static func dial(_ fd: Int32, _ a: sockaddr_in) -> Int32 {
        var a = a
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    /// TCP 握手耗时（毫秒），失败返回 nil
    static func tcpPing(_ ip: String, _ port: Int, iface: String?, timeoutMs: Int32 = 4000) -> Double? {
        guard let a = addr(ip, port), let fd = openSocket(SOCK_STREAM, iface) else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let t0 = DispatchTime.now().uptimeNanoseconds
        if dial(fd, a) != 0 {
            guard errno == EINPROGRESS else { return nil }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&p, 1, timeoutMs) == 1 else { return nil }
            var e: Int32 = 0; var l = socklen_t(4)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &l) == 0, e == 0 else { return nil }
        }
        return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
    }

    /// 直接向公共 DNS 查 A（或 AAAA）记录，避免结果受 v2rayN 的 DNS 影响
    static func resolve(_ host: String, iface: String, v6: Bool = false) -> String? {
        if addr(host, 0) != nil { return host }
        for s in dnsServers { if let ip = query(host, s, iface, v6) { return ip } }
        return nil
    }

    private static func query(_ host: String, _ server: String, _ iface: String, _ v6: Bool) -> String? {
        guard let a = addr(server, 53), let fd = openSocket(SOCK_DGRAM, iface) else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 1, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard dial(fd, a) == 0 else { return nil }
        let i1 = UInt8.random(in: 0...255), i2 = UInt8.random(in: 0...255)
        var m: [UInt8] = [i1, i2, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        for l in host.split(separator: ".") {
            guard l.utf8.count < 64 else { return nil }
            m.append(UInt8(l.utf8.count)); m += Array(l.utf8)
        }
        m += [0, 0, v6 ? 28 : 1, 0, 1]
        guard send(fd, m, m.count, 0) == m.count else { return nil }
        var b = [UInt8](repeating: 0, count: 2048)
        let n = recv(fd, &b, b.count, 0)
        guard n > m.count, b[0] == i1, b[1] == i2 else { return nil }
        var o = m.count
        for _ in 0..<(Int(b[6]) << 8 | Int(b[7])) {
            while o < n, b[o] != 0, b[o] & 0xC0 != 0xC0 { o += Int(b[o]) + 1 }
            guard o < n else { return nil }
            o += b[o] == 0 ? 1 : 2
            guard o + 10 <= n else { return nil }
            let type = Int(b[o]) << 8 | Int(b[o + 1]), len = Int(b[o + 8]) << 8 | Int(b[o + 9])
            o += 10
            guard o + len <= n else { return nil }
            if v6, type == 28, len == 16 {
                return stride(from: o, to: o + 16, by: 2).map { String(Int(b[$0]) << 8 | Int(b[$0 + 1]), radix: 16) }.joined(separator: ":")
            }
            if !v6, type == 1, len == 4 { return b[o..<o + 4].map(String.init).joined(separator: ".") }
            o += len
        }
        return nil
    }
}

// MARK: - Xray 子进程

final class XrayCore {
    static let missing = "没找到 Xray 核心，请先安装 v2rayN 客户端"
    /// 只用于测试
    nonisolated(unsafe) static var override: URL?
    /// 本程序不带 Xray，用这台电脑上 v2rayN 的。每次都重新找，装好 v2rayN 后不用重启本程序
    static var binary: URL? { (override.map { [$0] } ?? candidates()).first { FileManager.default.isExecutableFile(atPath: $0.path) } }
    /// 依次为：v2rayN 正在用的（会随它更新）、v2rayN 安装包里自带的、Homebrew 装的
    private static func candidates() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser, inApp = "Contents/MacOS/bin/xray/xray"
        let apps = [URL(fileURLWithPath: "/Applications/v2rayN.app"), home.appendingPathComponent("Applications/v2rayN.app")]
            + (NSWorkspace.shared.urlForApplication(withBundleIdentifier: "2dust.v2rayN").map { [$0] } ?? [])
        return [home.appendingPathComponent("Library/Application Support/v2rayN/bin/xray/xray")] + apps.map { $0.appendingPathComponent(inApp) }
            + ["/opt/homebrew/bin/xray", "/usr/local/bin/xray"].map { URL(fileURLWithPath: $0) }
    }
    private static func found() throws -> URL { guard let b = binary else { throw AppError(missing) }; return b }
    let port: Int, interface: String, link: String
    private let proc = Process()

    // 登记所有核心进程：退出时连同“正在启动、还没交给 Monitor”的一起结束
    private static let lock = NSLock()
    nonisolated(unsafe) private static var live: [Int32: Process] = [:]
    nonisolated(unsafe) private static var closed = false
    private static func savePids() {   // 调用时须持有锁
        try? live.keys.map(String.init).joined(separator: "\n").write(to: Files.pids, atomically: true, encoding: .utf8)
    }
    static func stopAll() {
        lock.lock(); defer { lock.unlock() }
        closed = true
        for p in live.values where p.isRunning { p.terminate() }
        live = [:]; savePids()
    }
    nonisolated(unsafe) private static var known: (key: String, version: String)?
    /// 核心版本，如 26.11.9；读不到时为空。v2rayN 更新核心后文件会变，这时才重新读
    static func version() -> String {
        guard let b = binary else { return "" }
        let key = fileKey(b)
        if let k = lock.withLock({ known }), k.key == key { return k.version }
        let v = readVersion(b)
        lock.withLock { known = (key, v) }
        return v
    }
    /// 路径加修改时间，v2rayN 更新核心后会变
    private static func fileKey(_ b: URL) -> String {
        let m = (try? FileManager.default.attributesOfItem(atPath: b.path))?[.modificationDate] as? Date
        return b.path + "|\(m?.timeIntervalSince1970 ?? 0)"
    }
    private static func readVersion(_ b: URL) -> String {
        let p = Process(), o = Pipe()
        p.executableURL = b; p.arguments = ["version"]
        p.standardOutput = o; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        return parseVersion(t)
    }
    nonisolated(unsafe) private static var knownLegacy: (key: String, legacy: Bool)?
    /// 这个核心要不要用旧写法。各人 v2rayN 里的 Xray 新旧不一：新版（26.12.22 起）删掉了 vnext，旧版（如 25.3.6）只认 vnext，
    /// 中间的都认。所以拿一个虚构节点让核心自己检查，不靠版本号猜
    static func legacy(_ b: URL) -> Bool {
        let key = fileKey(b)
        if let k = lock.withLock({ knownLegacy }), k.key == key { return k.legacy }
        guard let l = try? VlessLink("vless://11111111-2222-3333-4444-555555555555@example.com:443?type=tcp"),
              let new = try? l.xrayConfig(socksPort: 10000, interface: "en0"), let old = try? l.xrayConfig(socksPort: 10000, interface: "en0", legacy: true) else { return false }
        func accepts(_ c: Data) -> Bool { do { return try check(b, c) == nil } catch { return false } }
        let v = !accepts(new) && accepts(old)   // 都不接受时按新写法，报错信息更有用
        lock.withLock { knownLegacy = (key, v) }
        return v
    }
    static func parseVersion(_ t: String) -> String {
        let w = t.split(whereSeparator: \.isWhitespace)
        return w.count > 1 && w[0] == "Xray" ? String(w[1]) : ""
    }
    var alive: Bool { proc.isRunning }
    var pid: Int32 { proc.processIdentifier }

    init(link: String, interface: String) throws {
        guard let p = Net.freePort() else { throw AppError("找不到可用的本地端口") }
        port = p; self.interface = interface; self.link = link
        // 配置走标准输入，不把节点密钥写到临时文件
        let bin = try Self.found()
        let cfg = try VlessLink(link).xrayConfig(socksPort: p, interface: interface, legacy: Self.legacy(bin))
        let stdin = Pipe()
        proc.executableURL = bin
        proc.arguments = ["run", "-c", "stdin:"]
        proc.standardInput = stdin
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try Self.lock.withLock {
            guard !Self.closed else { throw AppError("程序正在退出") }
            try proc.run()
            Self.live[proc.processIdentifier] = proc; Self.savePids()
        }
        do {
            try stdin.fileHandleForWriting.write(contentsOf: cfg)
            try stdin.fileHandleForWriting.close()
        } catch { stop(); throw error }
        for _ in 0..<50 {
            if !proc.isRunning { stop(); throw AppError("Xray 核心启动失败，可以试试把 v2rayN 和它的 Xray 核心更新到最新") }
            if Net.tcpPing("127.0.0.1", p, iface: nil, timeoutMs: 200) != nil { return }
            usleep(100_000)
        }
        stop(); throw AppError("Xray 核心启动超时")
    }
    func stop() {
        if proc.isRunning { proc.terminate() }
        Self.lock.withLock { Self.live[proc.processIdentifier] = nil; Self.savePids() }
    }

    static func validate(_ link: String) throws {
        let b = try found()
        let cfg = try VlessLink(link).xrayConfig(socksPort: 10000, interface: Net.primaryInterface() ?? "en0", legacy: legacy(b))
        if let e = try check(b, cfg) { throw AppError("Xray 不接受这个节点：" + e) }
    }
    /// 让核心检查配置，不启动。接受时返回 nil，不接受时返回原因
    private static func check(_ b: URL, _ cfg: Data) throws -> String? {
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = b; p.arguments = ["run", "-test", "-c", "stdin:"]
        p.standardInput = i; p.standardOutput = o; p.standardError = o
        try p.run()
        try i.fileHandleForWriting.write(contentsOf: cfg); try i.fileHandleForWriting.close()
        let out = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus != 0 else { return nil }
        let last = out.split(separator: "\n").last.map(String.init) ?? ""
        return last.components(separatedBy: " > ").last ?? last
    }
}

// MARK: - 测量

struct Sample: Identifiable {
    /// 这一轮测过速（包括测速失败）
    var tested: Bool { mbps != nil || error.contains("测速：") }
    let id = UUID()
    var time = Date()
    var node = "", server = "", ip = "", iface = ""
    var status = "ok"            // ok / partial 部分失败但仍连通 / fail 断连 / local_down 本机断网 / app_error 监控程序自身出错
    var localMs: Double?         // 本地网络对照：直连国内公共 DNS 的握手耗时
    var tcpMs: Double?           // 本机直连代理服务器的握手耗时
    var firstMs: Double?         // 新建连接完成一次请求
    var delayMs: Double?         // 复用连接的一次请求
    var mbps: Double?
    var bytes = 0
    var seconds: Double?
    var error = ""
    var isp = ""                 // 本地网络的运营商，没查到时为空
    var app = "", xray = ""      // 本程序和 Xray 核心的版本

    /// 1.10 及以前的表头。新字段只加在最后，旧日志照样能读
    static let oldHeader = "time,node,server,server_ip,status,local_ms,tcp_ms,first_ms,delay_ms,speed_mbps,bytes,download_sec,interface,error"
    /// 同一节点在同一轮有多条结果时（列表里有重复节点）取哪条：能连通的优先
    static func rank(_ status: String) -> Int { ["ok": 3, "partial": 2, "fail": 1][status] ?? 0 }
    static let header = oldHeader + ",isp,app_version,xray_version"
    /// 一行的字段数对不对；写了一半的行、表头以外的内容不算
    static func complete(_ fields: [String]) -> Bool { fields.count == 14 || fields.count == 17 }
    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.timeZone = .current; return f
    }()
    var csv: String {
        func n(_ v: Double?, _ d: Int = 1) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "" }
        func s(_ v: String) -> String { "\"" + v.replacingOccurrences(of: "\"", with: "\"\"").replacingOccurrences(of: "\n", with: " ") + "\"" }
        return [Self.iso.string(from: time), s(node), s(server), ip, status, n(localMs), n(tcpMs), n(firstMs), n(delayMs),
                n(mbps, 2), String(bytes), n(seconds, 3), iface, s(error), s(isp), app, xray].joined(separator: ",")
    }
}

enum Probe {
    static let delayURL = "https://www.google.com/generate_204"
    static let backupURL = "https://cp.cloudflare.com/generate_204"
    /// 每测这么多次延迟，测一次速度
    static let speedEvery = 30
    /// since：距上次测速的有效轮数。所有节点在同一轮测速，便于对比；还没测过速的节点先补测一次
    static func needsSpeed(since: Int, tested: Bool) -> Bool { !tested || since >= speedEvery }
    static func speedURL(_ bytes: Int) -> String { "https://speed.cloudflare.com/__down?bytes=\(bytes)" }

    private static func curl(port: Int, timeout: Int, format: String, urls: [String]) -> (code: Int32, lines: [[String]]) {
        let p = Process(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.environment = [:]
        p.arguments = ["-q", "-s", "-m", String(timeout), "-x", "socks5h://127.0.0.1:\(port)", "-w", format + "\\n"]
            + urls.flatMap { ["-o", "/dev/null", $0] }
        p.standardOutput = o; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, []) }
        let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, t.split(separator: "\n").map { $0.split(separator: " ").map(String.init) })
    }

    private static func reason(_ curl: Int32, http: String) -> String {
        switch curl {
        case 0: return "HTTP \(http)"
        case 28: return "超时"
        case 35: return "TLS 握手失败"
        case 52, 56: return "连接被断开"
        case 7, 97: return "代理连接失败"
        default: return "curl \(curl)"
        }
    }

    private static let delayFormat = "%{exitcode} %{http_code} %{time_total} %{num_connects}"
    /// 按是否新建连接区分两种耗时。第一次失败时第二次会重新建连，不能当作往返延迟
    static func parseDelay(_ lines: [[String]]) -> (first: Double?, reused: Double?) {
        var first: Double?, reused: Double?
        for l in lines where l.count == 4 && l[0] == "0" && l[1] == "204" {
            guard let t = Double(l[2]) else { continue }
            if l[3] == "0" { reused = reused ?? t * 1000 } else { first = first ?? t * 1000 }
        }
        return (first, reused)
    }

    static func delay(_ s: inout Sample, port: Int) {
        // 同一条连接请求两次：第一次含建连，第二次只算往返，与 v2rayN 的“真连接延迟”口径接近
        var r = curl(port: port, timeout: 6, format: delayFormat, urls: [delayURL, delayURL])
        (s.firstMs, s.delayMs) = parseDelay(r.lines)
        if s.firstMs != nil, s.delayMs == nil {   // 能连上，但没有复用到连接，再测一次
            r = curl(port: port, timeout: 6, format: delayFormat, urls: [delayURL, delayURL])
            s.delayMs = parseDelay(r.lines).reused
        }
        if s.delayMs == nil {
            if s.firstMs != nil { s.status = "partial"; s.error = "延迟：连接不稳定，没有得到有效值"; return }
            s.error = "延迟：" + reason(r.code, http: r.lines.last?.dropFirst().first ?? "000")
            // 换一个目标再试，避免把 Google 自己的问题当成节点断连
            let b = curl(port: port, timeout: 6, format: "%{exitcode} %{http_code}", urls: [backupURL])
            let up = b.lines.first == ["0", "204"]
            s.status = up ? "partial" : "fail"
            s.error += up ? "，备用目标正常" : "，备用目标也失败"
        }
    }

    static func speed(_ s: inout Sample, port: Int, bytes: Int) {
        let r = curl(port: port, timeout: 15, format: "%{http_code} %{size_download} %{time_starttransfer} %{time_total}", urls: [speedURL(bytes)])
        var err = reason(r.code, http: r.lines.first?.first ?? "000")
        if let l = r.lines.first, l.count == 4, l[0] == "200", let size = Double(l[1]), let a = Double(l[2]), let b = Double(l[3]), size > 0, b > a {
            s.bytes = Int(size); s.seconds = b - a
            s.mbps = size * 8 / 1e6 / (b - a)
            if s.status == "fail" { s.status = "partial" }   // 能下载就不是断连
            if r.code == 0, Int(size) == bytes { return }
            err = "只下载了 \(Int(size)) 字节，" + err
        }
        if s.status == "ok" { s.status = "partial" }
        s.error += (s.error.isEmpty ? "" : "；") + "测速：" + err
    }
}

// MARK: - 日志

enum Files {
    /// 测试实例用单独的记录，不影响正在使用的 App
    static let testing = ProcessInfo.processInfo.environment["PROXYMONITOR_HOME"] != nil
    nonisolated(unsafe) static let store = testing ? UserDefaults(suiteName: "local.proxymonitor.test")! : .standard
    /// 环境变量只用于测试时换目录
    private static let home = ProcessInfo.processInfo.environment["PROXYMONITOR_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser
    static let logs = home.appendingPathComponent("Library/Logs/ProxyMonitor")
    static let support = home.appendingPathComponent("Library/Application Support/ProxyMonitor")
    static var nodes: URL { support.appendingPathComponent("nodes.json") }
    static var pids: URL { support.appendingPathComponent("core.pids") }

    static func prepare() {
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    nonisolated(unsafe) private static var checked: URL?
    /// 升级当天的日志已有旧表头，换成新的，其余内容不动
    static func upgradeHeader(_ u: URL) throws {
        let d = try Data(contentsOf: u), old = Data(("\u{FEFF}" + Sample.oldHeader + "\n").utf8)
        guard d.starts(with: old) else { return }
        try (Data(("\u{FEFF}" + Sample.header + "\n").utf8) + d.dropFirst(old.count)).write(to: u, options: .atomic)
    }
    static func append(_ s: Sample) throws {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let u = logs.appendingPathComponent("proxy-\(f.string(from: s.time)).csv")
        if !FileManager.default.fileExists(atPath: u.path) {
            try Data(("\u{FEFF}" + Sample.header + "\n").utf8).write(to: u)
        } else if checked != u { try upgradeHeader(u) }
        checked = u
        let h = try FileHandle(forWritingTo: u); defer { try? h.close() }
        try h.seekToEnd(); try h.write(contentsOf: Data((s.csv + "\n").utf8))
    }
    /// 从日志取回每个节点 since 之后的结果和其中的测速，用来在启动时恢复折线图
    static func recent(_ nodes: [Node], since: Date) -> [UUID: (all: [Sample], speed: [Sample])] {
        var out: [UUID: (all: [Sample], speed: [Sample])] = [:], ids: [String: [UUID]] = [:]
        for n in nodes { out[n.id] = ([], []); ids[n.serverKey, default: []].append(n.id) }
        // 从新到旧逐条加入；同一轮已有结果时只留较好的一条
        func put(_ s: Sample, _ a: inout [Sample]) {
            if let l = a.last, l.time == s.time { if Sample.rank(s.status) > Sample.rank(l.status) { a[a.count - 1] = s } }
            else { a.append(s) }
        }
        let first = "proxy-\(Stats.dayString(since)).csv"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? [])
            .filter { $0.hasPrefix("proxy-") && $0.hasSuffix(".csv") && $0 >= first }.sorted(by: >)
        for f in files {
            guard let d = try? Data(contentsOf: logs.appendingPathComponent(f)) else { continue }
            for line in String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline).reversed() {
                let c = Stats.fields(line)
                guard Sample.complete(c), let same = ids[Node.key(c[2])], let t = Sample.iso.date(from: c[0]), t >= since else { continue }
                var s = Sample(); s.time = t; s.node = c[1]; s.server = c[2]; s.ip = c[3]; s.status = c[4]
                s.localMs = Double(c[5]); s.tcpMs = Double(c[6]); s.firstMs = Double(c[7]); s.delayMs = Double(c[8]); s.mbps = Double(c[9])
                s.bytes = Int(c[10]) ?? 0; s.seconds = Double(c[11]); s.iface = c[12]; s.error = c[13]
                if c.count == 17 { s.isp = c[14]; s.app = c[15]; s.xray = c[16] }
                for id in same {
                    put(s, &out[id]!.all)
                    if s.tested { put(s, &out[id]!.speed) }
                }
            }
        }
        return out.mapValues { ($0.all.reversed(), $0.speed.reversed()) }
    }
    static func loadNodes() throws -> [Node] {
        guard FileManager.default.fileExists(atPath: nodes.path) else { return [] }
        return try JSONDecoder().decode([Node].self, from: Data(contentsOf: nodes))
    }
    static func saveNodes(_ n: [Node]) throws {
        try JSONEncoder().encode(n).write(to: nodes, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: nodes.path)
    }
    /// 进程的启动参数，不含程序名；读不到时为空
    static func arguments(_ pid: Int32) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid], n = 0
        guard sysctl(&mib, 3, nil, &n, nil, 0) == 0, n > 4 else { return [] }
        var b = [UInt8](repeating: 0, count: n)
        guard sysctl(&mib, 3, &b, &n, nil, 0) == 0, n > 4 else { return [] }
        // 格式：参数个数（4 字节）、程序路径、若干个 0、各个参数以 0 结尾
        let argc = Int(b[0]) | Int(b[1]) << 8, body = b[4..<n]
        guard let end = body.firstIndex(of: 0), let start = body[end...].firstIndex(where: { $0 != 0 }) else { return [] }
        return body[start...].split(separator: 0, maxSplits: argc, omittingEmptySubsequences: false).prefix(argc).dropFirst().map { String(decoding: $0, as: UTF8.self) }
    }
    /// 上次若异常退出，清掉遗留的核心进程。
    /// v2rayN 用的是同一个程序文件，进程号又可能被重复使用，所以还要看启动参数：本程序从标准输入读配置，v2rayN 从文件读
    static func reapOrphans() {
        guard let t = try? String(contentsOf: pids, encoding: .utf8) else { return }
        for pid in t.split(separator: "\n").compactMap({ Int32($0) }) {
            var b = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &b, 4096) > 0, ["xray", "proxymonitor-core", XrayCore.override?.lastPathComponent].contains(URL(fileURLWithPath: String(cString: b)).lastPathComponent),
               arguments(pid) == ["run", "-c", "stdin:"] { kill(pid, SIGTERM) }
        }
        try? FileManager.default.removeItem(at: pids)
    }
}
