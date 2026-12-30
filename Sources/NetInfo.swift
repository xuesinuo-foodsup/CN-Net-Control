import AppKit
import Network
import SystemConfiguration

/// 当前网络的概况。公网 IP 直连查询，不经过代理
struct NetInfo: Equatable, Sendable {
    enum V6: Equatable, Sendable { case none, addressOnly, online }
    var iface = "", kind = ""
    var v4Local = "", v4Public = ""
    var v6Local = "", v6Public = ""
    var mac = "", hardwareMac = ""
    var isp = ""              // 运营商，没查到时为空
    /// 实测 IPv6 是否绕过 TUN。safe 没有泄露，unknown 还没测或测不出结论，tunOff 没开 TUN 不用测
    enum Leak: Equatable, Sendable { case unknown, tunOff, safe, leak }
    var leak = Leak.unknown
    var ipv6: V6 { !v6Public.isEmpty ? .online : (v6Local.isEmpty ? .none : .addressOnly) }

    /// 只读本机信息，不联网
    static func local() -> NetInfo {
        var n = NetInfo()
        guard let iface = Net.primaryInterface() else { return n }
        n.iface = iface
        for i in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] where SCNetworkInterfaceGetBSDName(i) as String? == iface {
            n.hardwareMac = (SCNetworkInterfaceGetHardwareAddressString(i) as String?) ?? ""
            n.kind = (SCNetworkInterfaceGetLocalizedDisplayName(i) as String?) ?? ""
        }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return n }
        defer { freeifaddrs(head) }
        for p in sequence(first: head!, next: { $0.pointee.ifa_next }) where String(cString: p.pointee.ifa_name) == iface {
            guard let a = p.pointee.ifa_addr else { continue }
            switch Int32(a.pointee.sa_family) {
            case AF_INET where n.v4Local.isEmpty: n.v4Local = text(a)
            case AF_INET6 where n.v6Local.isEmpty:
                let t = text(a); if isGlobalV6(t) { n.v6Local = t }
            case AF_LINK:
                a.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { d in
                    guard d.pointee.sdl_alen == 6 else { return }
                    let base = UnsafeRawPointer(d) + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + Int(d.pointee.sdl_nlen)
                    n.mac = (0..<6).map { String(format: "%02x", base.load(fromByteOffset: $0, as: UInt8.self)) }.joined(separator: ":")
                }
            default: break
            }
        }
        return n
    }

    private static func text(_ a: UnsafeMutablePointer<sockaddr>) -> String {
        var b = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(a, socklen_t(a.pointee.sa_len), &b, socklen_t(b.count), nil, 0, NI_NUMERICHOST) == 0 else { return "" }
        return String(cString: b).components(separatedBy: "%")[0]
    }
    /// 公网单播地址 2000::/3；排除 fe80 链路本地和 fc/fd 私有地址
    static func isGlobalV6(_ s: String) -> Bool { s.contains(":") && (s.first == "2" || s.first == "3") && s.prefix(while: { $0 != ":" }).count == 4 }

    /// tun：v2rayN 是否开启了 TUN，没开时不做泄露实测
    static func load(tun: Bool) -> NetInfo {
        var n = local()
        guard !n.iface.isEmpty else { return n }
        n.v4Public = publicIP(v6: false, iface: n.iface) ?? ""
        n.isp = carrier(iface: n.iface)
        if !n.v6Local.isEmpty {
            n.v6Public = publicIP(v6: true, iface: n.iface) ?? ""
            n.leak = probeLeak(n, tun: tun)
            // 切换网络或 TUN 重启的瞬间会短暂直连，隔几秒再测仍然泄露才算
            if n.leak == .leak { sleep(3); n.leak = probeLeak(n, tun: tun) }
        }
        return n
    }

    /// iface 为 nil 时走系统默认路由，和普通程序一样会进 TUN
    private static func fetch(_ host: String, _ path: String, ip: String, v6: Bool, iface: String?) -> Data? {
        let p = Process(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl"); p.environment = [:]
        p.arguments = ["-q", "-s", "-f", "-m", "5", v6 ? "-6" : "-4", "--noproxy", "*"] + (iface.map { ["--interface", $0] } ?? [])
            + ["--resolve", "\(host):443:\(v6 ? "[\(ip)]" : ip)", "https://\(host)\(path)"]
        p.standardOutput = o; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return p.terminationStatus == 0 ? d : nil
    }

    private static let trace = (host: "www.cloudflare.com", path: "/cdn-cgi/trace")
    private static func publicIP(v6: Bool, iface: String) -> String? {
        for (host, path) in [(v6 ? "ipv6.ddnspod.com" : "ipv4.ddnspod.com", "/"), trace] {
            guard let ip = Net.resolve(host, iface: iface, v6: v6), let d = fetch(host, path, ip: ip, v6: v6, iface: iface) else { continue }
            if let r = parseIP(String(decoding: d, as: UTF8.self), v6: v6) { return r }
        }
        return nil
    }

    // MARK: 运营商

    private static func carrier(iface: String) -> String {
        for (host, path) in [("myip.ipip.net", "/json"), ("whois.pconline.com.cn", "/ipJson.jsp?json=true")] {
            guard let ip = Net.resolve(host, iface: iface), let d = fetch(host, path, ip: ip, v6: false, iface: iface) else { continue }
            let r = parseCarrier(d); if !r.isEmpty { return r }
        }
        return ""
    }
    /// 两个来源的格式：ipip 的 location 最后一项；pconline（GBK 编码）的 addr 里空格后面的部分
    static func parseCarrier(_ d: Data) -> String {
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let t = String(data: d, encoding: .utf8) ?? String(data: d, encoding: gbk),
              let o = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] else { return "" }
        if let l = (o["data"] as? [String: Any])?["location"] as? [String] { return l.count == 5 ? shortCarrier(l[4]) : "" }
        guard let a = o["addr"] as? String, let sp = a.firstIndex(of: " ") else { return "" }
        return shortCarrier(String(a[sp...]))
    }
    /// 国内运营商统一成简称，同一家在日志里只有一种写法；其他原样保留
    static func shortCarrier(_ raw: String) -> String {
        let s = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return ["电信", "联通", "移动", "铁通", "广电", "教育网"].first { s.contains($0) } ?? s
    }

    // MARK: IPv6 泄露实测

    /// 用默认路由访问 Cloudflare，看对方见到的 IPv6 是不是本机的。不用国内网站测：v2rayN 的分流规则本来就让它们直连
    private static func probeLeak(_ n: NetInfo, tun: Bool) -> Leak {
        guard tun else { return .tunOff }
        guard let ip = Net.resolve(trace.host, iface: n.iface, v6: true) else { return .unknown }
        func seen(_ iface: String?) -> String? { fetch(trace.host, trace.path, ip: ip, v6: true, iface: iface).flatMap { parseIP(String(decoding: $0, as: UTF8.self), v6: true) } }
        return judgeLeak(own: [n.v6Local, n.v6Public], exit: seen(nil), direct: { seen(n.iface) != nil })
    }
    /// exit 为默认路由的出口地址，nil 表示没连通。没连通时，只有直连能通才说明是被 TUN 拦下，否则可能只是网络问题
    static func judgeLeak(own: [String], exit: String?, direct: () -> Bool) -> Leak {
        guard let exit else { return direct() ? .safe : .unknown }
        // 同一台机器会有多个临时地址，前 64 位相同就是同一个网络
        guard let e = prefix64(exit) else { return .unknown }
        return own.contains { prefix64($0) == e } ? .leak : .safe
    }
    static func prefix64(_ s: String) -> [UInt8]? {
        var a = in6_addr()
        return inet_pton(AF_INET6, s, &a) == 1 ? withUnsafeBytes(of: a) { Array($0.prefix(8)) } : nil
    }

    /// 返回内容可能是纯 IP，也可能是 Cloudflare 的 key=value
    static func parseIP(_ t: String, v6: Bool) -> String? {
        for l in t.split(whereSeparator: \.isNewline) {
            let s = (l.hasPrefix("ip=") ? String(l.dropFirst(3)) : String(l)).trimmingCharacters(in: .whitespaces)
            var b = in6_addr(), a = in_addr()
            if v6 ? inet_pton(AF_INET6, s, &b) == 1 : inet_pton(AF_INET, s, &a) == 1 { return s }
        }
        return nil
    }
}

@MainActor
final class NetStatus: ObservableObject {
    static let shared = NetStatus()
    @Published var info = NetInfo.local()
    @Published var v2rayN = V2rayN.settings()
    func isCurrent(_ n: Node) -> Bool { v2rayN?.currentKey.map { $0 == (try? VlessLink(n.link).key) } ?? false }
    var ipv6Check: Check { .ipv6(info, v2rayN) }
    /// 本机网络是否可用，不经过代理
    enum Link: Equatable, Sendable { case unknown, noInterface, unreachable, online }
    @Published private(set) var link = Link.unknown
    /// 这台电脑上没有 Xray 核心，测不了
    @Published var coreMissing = XrayCore.binary == nil
    @Published private(set) var v2rayNRunning = V2rayN.running()
    var networkCheck: Check { .network(link) }
    var tunCheck: Check { .tun(running: v2rayNRunning, v2rayN) }
    private var linkTimer: Timer?, probing = false, probeAgain = false
    @Published var loading = false
    @Published var updated: Date?
    private let path = NWPathMonitor()
    private var timer: Timer?
    private var pending: Task<Void, Never>?

    private var fileTimer: Timer?
    private var fileDate: Date?

    /// 重新检查的时机：换网、唤醒、切到前台、每 30 分钟；v2rayN 改了设置或换了线路也会跟上
    init() {
        // 网络切换时会连续触发多次，稍等再查
        path.pathUpdateHandler = { [weak self] _ in Task { @MainActor in self?.refresh(after: 1.5); await self?.probeLink() } }
        path.start(queue: .main)
        // 唤醒后网卡需要几秒才能拿到地址
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh(after: 3) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer = Self.every(1800) { [weak self] in self?.refresh() }
        fileTimer = Self.every(3) { [weak self] in self?.followV2rayN() }
        linkTimer = Self.every(10) { [weak self] in Task { await self?.probeLink() } }
    }

    /// 没有联网的网卡立即算断网；有网卡时直连国内公共 DNS，连续两次不通才算，避免偶尔丢包误报
    func probeLink() async {
        if probing { probeAgain = true; return }   // 测量途中又换了网，测完再来一次
        probing = true; defer { probing = false }
        repeat {
            probeAgain = false
            let l = await withCheckedContinuation { c in
                DispatchQueue.global(qos: .userInitiated).async {
                    func once() -> Link { Net.primaryInterface().map { Net.localCheck($0) == nil ? .unreachable : .online } ?? .noInterface }
                    var r = once()
                    if r == .unreachable { sleep(1); r = once() }
                    c.resume(returning: r)
                }
            }
            if !probeAgain, l != link { link = l }
        } while probeAgain
    }
    private static func every(_ s: Double, _ f: @escaping @MainActor () -> Void) -> Timer {
        let t = Timer(timeInterval: s, repeats: true) { _ in Task { @MainActor in f() } }
        RunLoop.main.add(t, forMode: .common); return t
    }
    private func followV2rayN() {
        let none = XrayCore.binary == nil; if none != coreMissing { coreMissing = none }
        let on = V2rayN.running(); if on != v2rayNRunning { v2rayNRunning = on }
        let d = (try? FileManager.default.attributesOfItem(atPath: V2rayN.configFile.path))?[.modificationDate] as? Date
        // TUN 启动、停止时设置文件不一定变，所以网卡也要看
        let up = v2rayN.map { $0.tunWanted && V2rayN.tunUp($0.tunAddress) }
        guard d != fileDate || up != v2rayN?.tun else { return }
        fileDate = d
        let old = v2rayN; loadV2rayN()
        // 改了 TUN 设置，之前的泄露结论作废；等 TUN 重启好再测
        if old?.tun != v2rayN?.tun || old?.ipv6 != v2rayN?.ipv6 { info.leak = .unknown; refresh(after: 5) }
    }
    private func loadV2rayN() { let s = V2rayN.settings(); if s != v2rayN { v2rayN = s } }

    func refresh(after delay: Double = 0) {
        pending?.cancel()
        pending = Task {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
            guard !Task.isCancelled else { return }
            loading = true
            // 先用本机信息更新检测结果，不必等公网 IP 查完；网卡没变时保留上次的公网 IP
            var l = NetInfo.local()
            if l.iface == info.iface, l.v4Local == info.v4Local, l.v6Local == info.v6Local { l.v4Public = info.v4Public; l.v6Public = info.v6Public; l.isp = info.isp; l.leak = info.leak }
            info = l; loadV2rayN()
            let tun = v2rayN?.tun ?? false
            var n = await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: NetInfo.load(tun: tun)) } }
            guard !Task.isCancelled else { return }   // 有更新的一次在查，由它收尾
            // 公网 IP 没变，运营商就没变，偶尔查询失败时沿用
            if n.isp.isEmpty, !n.v4Public.isEmpty, n.v4Public == info.v4Public { n.isp = info.isp }
            info = n; updated = Date(); loading = false
            // 没查到运营商日志会缺一项，没测出是否泄露 IPv6 灯会一直黄着，都在一分钟后再试
            if !n.iface.isEmpty, n.isp.isEmpty || (tun && !n.v6Local.isEmpty && n.leak == .unknown) { refresh(after: 60) }
        }
    }
}
