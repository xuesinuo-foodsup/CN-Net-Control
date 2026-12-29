import Foundation

/// 一个节点在一段时间内的汇总。节点只按地址和端口区分，与名称、用户 ID 无关
struct NodeStats: Identifiable, Equatable, Sendable {
    fileprivate(set) var node: String    // 显示用的名称
    let server: String
    var id: String { Node.key(server) }
    var tests = 0            // 延迟测量次数（不含本机断网）
    var speedTests = 0       // 测速次数
    var drops = 0            // 断连次数：连续失败只算一次
    var downTests = 0        // 处于断连状态的测量次数，约等于分钟数
    var localDown = 0        // 本机断网或监控程序出错，不计入节点
    var delaySum = 0.0, delayCount = 0
    var speedSum = 0.0, speedCount = 0
    var avgDelay: Double? { delayCount > 0 ? delaySum / Double(delayCount) : nil }
    var avgSpeed: Double? { speedCount > 0 ? speedSum / Double(speedCount) : nil }
    fileprivate(set) var delays: [Double] = []
    var medianDelay: Double? { Stats.percentile(delays, 0.5) }
    var p95Delay: Double? { Stats.percentile(delays, 0.95) }
    /// 0–23 点各测了几次、其中断连几次
    struct Hour: Equatable, Sendable { var tests = 0, down = 0; var rate: Double? { tests > 0 ? Double(down) / Double(tests) : nil } }
    var hours = [Hour](repeating: Hour(), count: 24)
    /// 有记录的分钟数，以及从第一条记录到统计终点的总分钟数
    var minutes = 0, spanMinutes = 0
    var coverage: Double? { spanMinutes > 0 ? min(Double(minutes) / Double(spanMinutes), 1) : nil }
    fileprivate var first = "", last = ""     // 首末记录的时间
    fileprivate var lastDown: Date?
    init(node: String, server: String) { self.node = node; self.server = server }
}

/// 两条线路在同一轮里都有结果时的断连情况
struct PairStats: Identifiable, Equatable, Sendable {
    let a: String, b: String      // NodeStats.id
    var either = 0, both = 0
    var id: String { a + "\n" + b }
    var rate: Double { either > 0 ? Double(both) / Double(either) : 0 }
}

/// 一天里的一小段（10 分钟）在过去几天的汇总
struct RiskBin: Equatable, Sendable {
    static let minutes = 10, count = 1440 / minutes
    static let empty = [RiskBin](repeating: RiskBin(), count: count)
    var tests = 0, down = 0, slow = 0
    static func at(_ t: Date) -> Int? {
        let c = Calendar.current.dateComponents([.hour, .minute], from: t)
        return c.hour.flatMap { h in c.minute.map { (h * 60 + $0) / minutes } }
    }
    var text: String {
        guard tests > 0 else { return "没有数据" }
        func p(_ n: Int) -> String { let v = Double(n) / Double(tests) * 100; return v < 1 ? "<1%" : String(format: "%.0f%%", v) }
        let s = [down > 0 ? "断连 " + p(down) : nil, slow > 0 ? "高延迟 " + p(slow) : nil].compactMap { $0 }
        return s.isEmpty ? "正常" : s.joined(separator: "，")
    }
}

struct Report: Equatable, Sendable { var nodes: [NodeStats] = [], pairs: [PairStats] = [] }

enum Stats {
    /// 最近秩法：至少有 p 这么多的结果不超过它
    static func percentile(_ v: [Double], _ p: Double) -> Double? {
        v.isEmpty ? nil : v.sorted()[max(Int((Double(v.count) * p).rounded(.up)) - 1, 0)]
    }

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

    /// 逐轮读日志。同一轮各线路的记录时间相同且相邻；重复节点一轮只留一条，能连通的优先
    private static func eachRound(from: Date, to: Date, dir: URL, _ body: ([String: [String]]) -> Void) throws {
        let lo = "proxy-\(dayString(from)).csv", hi = "proxy-\(dayString(to)).csv"
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("proxy-") && $0.hasSuffix(".csv") && $0.count == lo.count && $0 >= lo && $0 <= hi }.sorted()
        var time = "", round: [String: [String]] = [:]
        for f in files {
            let text = String(decoding: try Data(contentsOf: dir.appendingPathComponent(f)), as: UTF8.self)
            for line in text.split(whereSeparator: \.isNewline) {
                let c = fields(line)
                guard Sample.complete(c), let t = c[0].first, t.isNumber else { continue }   // 跳过表头和写了一半的行
                if c[0] != time { body(round); round = [:]; time = c[0] }
                let key = Node.key(c[2])
                if let old = round[key], Sample.rank(old[4]) >= Sample.rank(c[4]) { continue }
                round[key] = c
            }
        }
        body(round)
    }
    /// 算不算到节点头上：本机断网、监控程序出错都不是节点的问题，也不打断或增加断连。
    /// 1.2 及以前把程序出错也记成 fail，特征是 error 里没有“延迟：”
    private static func counts(_ c: [String]) -> Bool { !(c[4] == "local_down" || c[4] == "app_error" || (c[4] == "fail" && !c[13].contains("延迟："))) }
    private static func isDown(_ c: [String]) -> Bool { c[4] == "fail" && Double(c[8]) == nil && Double(c[9]) == nil }

    /// 各节点过去 days 天（不含今天）每个时段的断连和高延迟次数。高延迟与黄灯同一门槛，能连通但没测到也算
    static func risks(_ nodes: [Node], days: Int = 7, now: Date = Date(), dir: URL = Files.logs) -> [String: [RiskBin]] {
        let cal = Calendar.current, keys = Set(nodes.map(\.serverKey))
        guard let from = cal.date(byAdding: .day, value: -days, to: now), let to = cal.date(byAdding: .day, value: -1, to: now) else { return [:] }
        var out = Dictionary(uniqueKeysWithValues: keys.map { ($0, RiskBin.empty) })
        try? eachRound(from: from, to: to, dir: dir) { round in
            for (k, c) in round where keys.contains(k) && counts(c) {
                let t = c[0].dropFirst(11)
                guard let h = Int(t.prefix(2)), let m = Int(t.dropFirst(3).prefix(2)), (0..<24).contains(h), (0..<60).contains(m) else { continue }
                let i = (h * 60 + m) / RiskBin.minutes, delay = Double(c[8])
                out[k]![i].tests += 1
                if isDown(c) { out[k]![i].down += 1 } else if delay.map({ $0 >= slowMs }) ?? true { out[k]![i].slow += 1 }
            }
        }
        return out
    }
    /// 从这个延迟起算高延迟：亮黄灯，折线图在这里画虚线
    static let slowMs = 250.0

    static func load(from: Date, to: Date, dir: URL = Files.logs, nodes: [Node] = [], now: Date = Date()) throws -> Report {
        // 列表里的节点显示现在的名称，重复的并列；已删除的显示日志里最后一次的名称
        let names = Dictionary(grouping: nodes, by: \.serverKey).mapValues { $0.map(\.name).joined(separator: " / ") }
        var all: [String: NodeStats] = [:]
        let iso = ISO8601DateFormatter()
        var pairs: [String: PairStats] = [:]
        try eachRound(from: from, to: to, dir: dir) { round in
            let down = round.compactMapValues { count($0) }, ids = down.keys.sorted()
            guard ids.count > 1 else { return }
            for i in ids.indices { for j in ids[(i + 1)...] {
                var p = pairs[ids[i] + "\n" + j] ?? PairStats(a: ids[i], b: j)
                if down[ids[i]]! || down[j]! { p.either += 1 }
                if down[ids[i]]!, down[j]! { p.both += 1 }
                pairs[p.id] = p
            } }
        }
        /// 计入一条记录，返回是否断连；不算到节点头上的返回 nil
        func count(_ c: [String]) -> Bool? {
            let key = Node.key(c[2])
            var s = all.removeValue(forKey: key) ?? NodeStats(node: c[1], server: c[2])
            defer { all[key] = s }
            s.node = names[key] ?? c[1]
            if s.first.isEmpty { s.first = c[0] }
            if s.last.prefix(16) != c[0].prefix(16) { s.minutes += 1 }   // 精确到分钟
            s.last = c[0]
            guard counts(c) else { s.localDown += 1; return nil }
            s.tests += 1
            let hour = Int(c[0].dropFirst(11).prefix(2)).flatMap { (0..<24).contains($0) ? $0 : nil }
            if let hour { s.hours[hour].tests += 1 }
            let delay = Double(c[8]), speed = Double(c[9])
            if let delay { s.delaySum += delay; s.delayCount += 1; s.delays.append(delay) }
            if let speed { s.speedSum += speed; s.speedCount += 1 }
            if speed != nil || c[13].contains("测速：") { s.speedTests += 1 }   // 没轮到测速时两者都没有
            let down = isDown(c)
            if down {
                if let hour { s.hours[hour].down += 1 }
                let now = iso.date(from: c[0])
                if let a = s.lastDown, let b = now, b.timeIntervalSince(a) <= gap {} else { s.drops += 1 }
                s.lastDown = now; s.downTests += 1
            } else { s.lastDown = nil }
            return down
        }
        // 覆盖率的终点：还在列表里的线路算到现在（或所选末日结束），已删除的算到最后一条记录
        let kept = Set(nodes.map(\.serverKey))
        let end = min(now, Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: to)!))
        for (k, s) in all {
            guard let a = iso.date(from: s.first), let b = iso.date(from: s.last) else { continue }
            // 最后一条就在几分钟内，说明正在监控，不把还没到的下一轮算成缺失
            let stop = kept.contains(k) && end.timeIntervalSince(b) > 180 ? end : b
            all[k]!.spanMinutes = Int(stop.timeIntervalSince1970 / 60) - Int(a.timeIntervalSince1970 / 60) + 1
        }
        // 与监控页顺序一致，已删除的线路排在后面
        let order = Dictionary(nodes.enumerated().map { ($1.serverKey, $0) }, uniquingKeysWith: { a, _ in a })
        return Report(nodes: all.values.sorted { (order[$0.id] ?? .max, $0.id) < (order[$1.id] ?? .max, $1.id) },
                      pairs: pairs.values.filter { $0.either > 0 }.sorted { ($1.both, $1.rate, $0.id) < ($0.both, $0.rate, $1.id) })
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
