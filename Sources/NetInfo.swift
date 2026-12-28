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

    static func load() -> NetInfo {
        var n = local()
        guard !n.iface.isEmpty else { return n }
        n.v4Public = publicIP(v6: false, iface: n.iface) ?? ""
        if !n.v6Local.isEmpty { n.v6Public = publicIP(v6: true, iface: n.iface) ?? "" }
        return n
    }

    private static func publicIP(v6: Bool, iface: String) -> String? {
        for (host, path) in [(v6 ? "ipv6.ddnspod.com" : "ipv4.ddnspod.com", "/"), ("www.cloudflare.com", "/cdn-cgi/trace")] {
            guard let ip = Net.resolve(host, iface: iface, v6: v6) else { continue }
            let p = Process(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl"); p.environment = [:]
            p.arguments = ["-q", "-s", "-m", "5", v6 ? "-6" : "-4", "--noproxy", "*", "--interface", iface,
                           "--resolve", "\(host):443:\(v6 ? "[\(ip)]" : ip)", "https://\(host)\(path)"]
            p.standardOutput = o; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { continue }
            let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
            if let r = parseIP(t, v6: v6) { return r }
        }
        return nil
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
        path.pathUpdateHandler = { [weak self] _ in Task { @MainActor in self?.refresh(after: 1.5) } }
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
    }
    private static func every(_ s: Double, _ f: @escaping @MainActor () -> Void) -> Timer {
        let t = Timer(timeInterval: s, repeats: true) { _ in Task { @MainActor in f() } }
        RunLoop.main.add(t, forMode: .common); return t
    }
    private func followV2rayN() {
        let d = (try? FileManager.default.attributesOfItem(atPath: V2rayN.configFile.path))?[.modificationDate] as? Date
        guard d != fileDate else { return }
        fileDate = d; loadV2rayN()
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
            if l.iface == info.iface, l.v4Local == info.v4Local, l.v6Local == info.v6Local { l.v4Public = info.v4Public; l.v6Public = info.v6Public }
            info = l; loadV2rayN()
            let n = await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: NetInfo.load()) } }
            guard !Task.isCancelled else { return }   // 有更新的一次在查，由它收尾
            info = n; updated = Date(); loading = false
        }
    }
}
