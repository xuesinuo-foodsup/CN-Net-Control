import Foundation

/// 一个节点在一段时间内的汇总
struct NodeStats: Identifiable, Equatable, Sendable {
    let node: String, server: String
    var id: String { node + "|" + server }
    var tests = 0            // 延迟测量次数（不含本机断网）
    var speedTests = 0       // 测速次数
    var drops = 0            // 断连次数：连续失败只算一次
    var downTests = 0        // 处于断连状态的测量次数，约等于分钟数
    var localDown = 0        // 本机断网或监控程序出错，不计入节点
    var delaySum = 0.0, delayCount = 0
    var speedSum = 0.0, speedCount = 0
    var avgDelay: Double? { delayCount > 0 ? delaySum / Double(delayCount) : nil }
    var avgSpeed: Double? { speedCount > 0 ? speedSum / Double(speedCount) : nil }
    fileprivate var lastDown: Date?
    init(node: String, server: String) { self.node = node; self.server = server }
}

enum Stats {
    /// 两次失败相隔超过这个时间（中间没有记录，如电脑睡眠），算作两次断连
    static let gap: TimeInterval = 300

    static func dayString(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// 最近 n 天，含今天
    static func lastDays(_ n: Int, now: Date = Date()) -> (Date, Date) {
        (Calendar.current.date(byAdding: .day, value: 1 - n, to: now)!, now)
    }

    static func load(from: Date, to: Date, dir: URL = Files.logs, nodes: [Node] = []) throws -> [NodeStats] {
        // 改过名的线路，旧名字下的记录并入现在的名字
        var renamed: [String: String] = [:]
        for n in nodes { for o in n.oldNames ?? [] { renamed[o + "|" + n.server] = n.name } }
        let lo = "proxy-\(dayString(from)).csv", hi = "proxy-\(dayString(to)).csv"
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("proxy-") && $0.hasSuffix(".csv") && $0.count == lo.count && $0 >= lo && $0 <= hi }.sorted()
        var all: [String: NodeStats] = [:]
        let iso = ISO8601DateFormatter()
        for f in files {
            let text = String(decoding: try Data(contentsOf: dir.appendingPathComponent(f)), as: UTF8.self)
            for line in text.split(whereSeparator: \.isNewline) {
                let c = fields(line)
                guard c.count == 14, let t = c[0].first, t.isNumber else { continue }   // 跳过表头和写了一半的行
                let name = renamed[c[1] + "|" + c[2]] ?? c[1], key = name + "|" + c[2]
                var s = all[key] ?? NodeStats(node: name, server: c[2])
                // 本机断网、监控程序出错都不是节点的问题；也不打断或增加断连。
                // 1.2 及以前把程序出错也记成 fail，特征是 error 里没有“延迟：”
                if c[4] == "local_down" || c[4] == "app_error" || (c[4] == "fail" && !c[13].contains("延迟：")) { s.localDown += 1; all[key] = s; continue }
                s.tests += 1
                let delay = Double(c[8]), speed = Double(c[9])
                if let delay { s.delaySum += delay; s.delayCount += 1 }
                if let speed { s.speedSum += speed; s.speedCount += 1 }
                if speed != nil || c[13].contains("测速：") { s.speedTests += 1 }   // 没轮到测速时两者都没有
                if c[4] == "fail", delay == nil, speed == nil {
                    let now = iso.date(from: c[0])
                    if let a = s.lastDown, let b = now, b.timeIntervalSince(a) <= gap {} else { s.drops += 1 }
                    s.lastDown = now; s.downTests += 1
                } else { s.lastDown = nil }
                all[key] = s
            }
        }
        // 与监控页顺序一致，已删除的线路排在后面
        let order = Dictionary(nodes.enumerated().map { ($1.name + "|" + $1.server, $0) }, uniquingKeysWith: { a, _ in a })
        return all.values.sorted { (order[$0.id] ?? .max, $0.id) < (order[$1.id] ?? .max, $1.id) }
    }

    static func fields(_ line: Substring) -> [String] {
        var out: [String] = [], cur: [UInt8] = [], quoted = false
        let b = Array(line.utf8); var i = 0
        while i < b.count {
            let ch = b[i]
            if ch == 34 {
                if quoted, i + 1 < b.count, b[i + 1] == 34 { cur.append(34); i += 1 } else { quoted.toggle() }
            } else if ch == 44, !quoted { out.append(String(decoding: cur, as: UTF8.self)); cur.removeAll(keepingCapacity: true) }
            else { cur.append(ch) }
            i += 1
        }
        out.append(String(decoding: cur, as: UTF8.self))
        return out
    }
}
