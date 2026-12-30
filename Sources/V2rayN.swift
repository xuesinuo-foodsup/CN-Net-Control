import AppKit
import SQLite3

/// 只读访问本机 v2rayN 的线路和设置，从不写入
enum V2rayN {
    /// 环境变量只用于测试
    static let dir = ProcessInfo.processInfo.environment["PROXYMONITOR_V2RAYN"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/v2rayN/guiConfigs")
    static var configFile: URL { dir.appendingPathComponent("guiNConfig.json") }

    /// v2rayN 软件是否开着。只看界面程序：它退出后，残留的核心进程不算
    static func running() -> Bool {
        NSWorkspace.shared.runningApplications.contains { !$0.isTerminated && ($0.bundleIdentifier == "2dust.v2rayN" || $0.executableURL?.lastPathComponent == "v2rayN") }
    }

    static let defaultTunAddress = "172.18.0.1/30"
    /// 有没有 v2rayN 建立的 TUN 网卡：名字是 utun 开头，IPv4 在它设置的网段里。其他 VPN 的网段不同，不会混淆
    static func tunUp(_ cidr: String) -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return false }
        defer { freeifaddrs(head) }
        return sequence(first: head, next: { $0.pointee.ifa_next }).contains { p in
            guard let a = p.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), p.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: p.pointee.ifa_name).hasPrefix("utun") else { return false }
            return a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { inSubnet($0.pointee.sin_addr, cidr) }
        }
    }
    static func inSubnet(_ ip: in_addr, _ cidr: String) -> Bool {
        let p = cidr.split(separator: "/"), bits = p.count > 1 ? Int(p[1]) ?? 30 : 30
        var n = in_addr()
        guard let f = p.first, inet_pton(AF_INET, String(f), &n) == 1, (1...32).contains(bits) else { return false }
        return (UInt32(bigEndian: ip.s_addr) ^ UInt32(bigEndian: n.s_addr)) >> UInt32(32 - bits) == 0
    }

    struct Settings: Equatable, Sendable {
        var tun = false           // TUN 是否真的在工作：设置里开着，并且虚拟网卡已经建立
        var tunWanted = false     // 设置里的 TUN 开关。v2rayN 会记住上次的值，刚打开还没启动 TUN 时它也是开着的
        var tunAddress = V2rayN.defaultTunAddress
        var ipv6 = false          // TUN 模式设置里的「启用 IPv6」
        var currentKey: String?   // 当前使用的线路，与 VlessLink.key 对应
    }
    struct Line: Sendable { let id: String, name: String, link: String }

    /// 没装 v2rayN、或设置文件读不懂时返回 nil
    static func settings() -> Settings? { (try? Data(contentsOf: configFile)).flatMap(settings) }
    static func settings(_ d: Data) -> Settings? {
        guard let g = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let t = g["TunModeItem"] as? [String: Any] else { return nil }
        var s = Settings(tunWanted: t["EnableTun"] as? Bool ?? false, ipv6: t["EnableIPv6Address"] as? Bool ?? false)
        if let a = t["IPv4Address"] as? String, !a.isEmpty { s.tunAddress = a }
        s.tun = s.tunWanted && tunUp(s.tunAddress)
        if let id = g["IndexId"] as? String, let l = try? lines().lines.first(where: { $0.id == id }) {
            s.currentKey = try? VlessLink(l.link).key
        }
        return s
    }

    /// 全部 VLESS 线路，以及不支持的其他协议数量
    static func lines() throws -> (lines: [Line], unsupported: Int) {
        let path = dir.appendingPathComponent("guiNDB.db").path
        guard FileManager.default.fileExists(atPath: path) else { throw AppError("没有找到 v2rayN 的线路数据") }
        var db: OpaquePointer?, st: OpaquePointer?
        defer { sqlite3_finalize(st); sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw AppError("打不开 v2rayN 的线路数据") }
        sqlite3_busy_timeout(db, 2000)
        guard sqlite3_prepare_v2(db, "select * from ProfileItem", -1, &st, nil) == SQLITE_OK else { throw AppError("v2rayN 的数据格式不认识，可能是版本不兼容") }
        var out: [Line] = [], other = 0
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw AppError("读取 v2rayN 线路时出错，请再试一次") }
            var r: [String: String] = [:]
            for i in 0..<sqlite3_column_count(st) {
                if let v = sqlite3_column_text(st, i) { r[String(cString: sqlite3_column_name(st, i))] = String(cString: v) }
            }
            if r["ConfigType"] == "5", let l = link(r) { out.append(Line(id: r["IndexId"] ?? "", name: r["Remarks"] ?? "", link: l)) } else { other += 1 }
        }
        return (out, other)
    }

    /// 与 v2rayN 导出分享链接的规则一致（VLESSFmt / BaseFmt）
    static func link(_ r: [String: String]) -> String? {
        func obj(_ k: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data((r[k] ?? "").utf8))) as? [String: Any] ?? [:] }
        let proto = obj("ProtoExtra"), tr = obj("TransportExtra")
        func p(_ k: String) -> String? { proto[k] as? String }
        func t(_ k: String) -> String? { tr[k] as? String }
        // 旧版 v2rayN 把用户 ID 存在 Id 列
        guard let id = [r["Password"], r["Id"]].compactMap({ $0 }).first(where: { !$0.isEmpty }),
              var host = r["Address"], !host.isEmpty, let port = r["Port"] else { return nil }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        let net = r["Network"].flatMap { $0.isEmpty ? nil : $0 } ?? "raw"
        var q: [(String, String?)] = [
            ("encryption", p("VlessEncryption")), ("flow", p("Flow")), ("security", r["StreamSecurity"]), ("sni", r["Sni"]),
            ("fp", r["Fingerprint"]), ("pbk", r["PublicKey"]), ("sid", r["ShortId"]), ("spx", r["SpiderX"]), ("pqv", r["Mldsa65Verify"]),
            ("alpn", r["StreamSecurity"] == "tls" ? r["Alpn"] : nil), ("ech", r["EchConfigList"]), ("vcn", r["VerifyPeerCertByName"]),
            ("pcs", r["CertSha"]), ("fm", r["Finalmask"]), ("type", net == "raw" ? "tcp" : net)]
        switch net {
        case "raw": q += [("headerType", t("RawHeaderType")), ("host", t("Host")), ("path", t("Path"))]
        case "ws", "httpupgrade": q += [("host", t("Host")), ("path", t("Path"))]
        case "xhttp": q += [("host", t("Host")), ("path", t("Path")), ("mode", t("XhttpMode")), ("extra", t("XhttpExtra"))]
        case "grpc": q += [("authority", t("GrpcAuthority")), ("serviceName", t("GrpcServiceName")), ("mode", t("GrpcMode"))]
        default: break
        }
        func e(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s }
        let qs = q.compactMap { k, v in v.flatMap { $0.isEmpty ? nil : "\(k)=\(e($0))" } }.joined(separator: "&")
        return "vless://\(e(id))@\(host):\(port)?\(qs)#\(e(r["Remarks"] ?? ""))"
    }
}

// MARK: - 检测

enum Light: String, Sendable { case green = "🟢", yellow = "🟡", red = "🔴", none = "⚪️"
    var severity: Int { switch self { case .none: 0; case .green: 1; case .yellow: 2; case .red: 3 } }
}

struct Check: Equatable, Sendable {
    var light = Light.none, detail = ""

    /// 整体状态：有红灯为红，没有红灯但有黄灯为黄，其余视为正常
    static func overall(_ l: [Light]) -> Light {
        l.contains(.red) ? .red : l.contains(.yellow) ? .yellow : .green
    }

    /// TUN 真的在工作才为绿；软件没开、没开 TUN、设置里开着但没启动都为红
    static func tun(running: Bool, _ s: V2rayN.Settings?) -> Check {
        guard running else { return Check(light: .red, detail: "v2rayN 没有运行") }
        guard let s else { return Check(detail: "没有读到 v2rayN 的设置") }
        return s.tun ? Check(light: .green, detail: "v2rayN 已开启 Tun 模式") : Check(light: .red, detail: "v2rayN 正在运行，但 Tun 模式" + (s.tunWanted ? "还没有启动" : "没有开启"))
    }
    static func network(_ l: NetStatus.Link) -> Check {
        switch l {
        case .unknown: return Check(detail: "正在检测…")
        case .noInterface: return Check(light: .red, detail: "本机断网：有线和 Wi-Fi 都没有连接")
        case .unreachable: return Check(light: .red, detail: "本机断网：已连接，但当前网络不可用")
        case .online: return Check(light: .green, detail: "网络正常")
        }
    }

    /// 本机有公网 IPv6 时 TUN 必须启用 IPv6，否则真实 IPv6 会绕过代理泄露；没有时应关闭
    static func ipv6(_ n: NetInfo, _ s: V2rayN.Settings?) -> Check {
        guard let s else { return Check(detail: "没有读到 v2rayN 的设置") }
        guard !n.iface.isEmpty else { return Check(detail: "本机未联网") }
        let has = n.ipv6 != .none, off = s.tun ? "" : "（TUN 当前未开启）"
        // 有 IPv6 时，设置正确还不够，实测没有泄露才是绿灯
        if has, s.ipv6 {
            switch n.leak {
            case .safe where s.tun: return Check(light: .green, detail: "本机有 IPv6，v2rayN 已启用，实测没有泄露")
            case .leak where s.tun: break
            default: return Check(light: .yellow, detail: s.tun ? "v2rayN 已启用 IPv6，还没测出是否泄露" : "v2rayN 已启用 IPv6，但 TUN 未开启，测不了是否泄露")
            }
            return Check(light: .red, detail: "v2rayN 已启用 IPv6，但实测本机真实 IPv6 仍会泄露，请检查 TUN 是否生效")
        }
        if !has, !s.ipv6 { return Check(light: .green, detail: "本机没有 IPv6，v2rayN 已关闭" + off) }
        return Check(light: .red, detail: (has ? "本机有 IPv6，请在 v2rayN 的 Tun 模式设置中开启「启用 IPv6」"
                                               : "本机没有 IPv6，请在 v2rayN 的 Tun 模式设置中关闭「启用 IPv6」") + off)
    }
    /// 延迟灯看近几分钟里最糟的一次：延迟忽高忽低时线路其实不能用，只看最近一次会在红黄绿之间跳
    static let delayWindow: TimeInterval = 300
    /// recent 按时间从旧到新，最后一条是当前结果
    static func delay(recent: [Sample]) -> Check {
        let now = delay(recent.last)
        // 以前的本机断网、监控程序出错不是线路的问题，已经恢复就不再计入
        let past = recent.dropLast().filter { !["local_down", "app_error"].contains($0.status) }.map { ($0, delay($0)) }
        guard now.light != .none, now.light != .red else { return now }
        let cur = recent.last?.delayMs == nil ? "当前没测到延迟" : "当前 \(now.detail)"
        if past.contains(where: { $0.0.status == "fail" }) { return Check(light: .red, detail: "\(cur)，5 分钟内有断连") }
        guard let worst = past.filter({ $0.1.light.severity > now.light.severity }).max(by: { ($0.1.light.severity, $0.0.delayMs ?? 0) < ($1.1.light.severity, $1.0.delayMs ?? 0) }) else { return now }
        return Check(light: worst.1.light, detail: "\(cur)，5 分钟内" + (worst.0.delayMs == nil ? "有一次没测到延迟" : "最差 \(worst.1.detail)"))
    }
    static let slowMs = Stats.slowMs
    /// 单次结果
    static func delay(_ s: Sample?) -> Check {
        guard let s else { return Check(detail: "还没有结果") }
        switch s.status {
        case "fail": return Check(light: .red, detail: "断连")
        case "local_down": return Check(light: .red, detail: "本机断网")
        case "app_error": return Check(light: .red, detail: "监控程序出错")
        default: break
        }
        guard let d = s.delayMs else { return Check(light: .yellow, detail: "能连通，但没测到延迟") }
        return Check(light: d < slowMs ? .green : d < 800 ? .yellow : .red, detail: String(format: "%.0f ms", d))
    }
    /// statuses 为各条监控中线路的最近状态，nil 表示还没有结果
    static func lines(_ statuses: [String?]) -> Check {
        let done = statuses.compactMap { $0 }, ok = done.filter { ["ok", "partial"].contains($0) }.count
        guard !statuses.isEmpty else { return Check(detail: "没有监控中的线路") }
        guard !done.isEmpty else { return Check(detail: "还没有结果") }
        return Check(light: ok == done.count ? .green : ok == 0 ? .red : .yellow, detail: "\(ok) / \(statuses.count) 条线路正常")
    }
}
