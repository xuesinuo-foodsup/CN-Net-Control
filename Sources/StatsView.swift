import SwiftUI

struct StatsView: View {
    @ObservedObject var m: Monitor
    @AppStorage("statsRange") private var range = 7      // 0 表示自定义
    @State private var from = Stats.lastDays(7).0
    @State private var pickedTo: Date?                  // nil 表示今天，跨天后自动跟着走
    @State private var report = Report()
    private var rows: [NodeStats] { report.nodes }
    @State private var error = ""
    @State private var loaded = false

    private struct Query: Equatable { let range: Int, from: Date, to: String, run: Date?, names: [String] }
    private var to: Date { pickedTo ?? Date() }
    private var toBinding: Binding<Date> {
        Binding(get: { to }, set: { pickedTo = Calendar.current.isDateInToday($0) ? nil : $0 })
    }
    private var period: (Date, Date) { range == 0 ? (from, to) : Stats.lastDays(range) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("时间段", selection: $range) {
                    Text("7 天").tag(7); Text("15 天").tag(15); Text("30 天").tag(30); Text("自定义").tag(0)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if range == 0 {
                    DatePicker("从", selection: $from, in: ...to, displayedComponents: .date).fixedSize()
                    DatePicker("到", selection: toBinding, in: from...max(from, Date()), displayedComponents: .date).fixedSize()
                } else {
                    Text("\(Stats.dayString(period.0)) 至 \(Stats.dayString(period.1))").foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
            }
            if !error.isEmpty { Text("读取日志失败：\(error)").foregroundStyle(.red) }
            if rows.isEmpty {
                Text(loaded ? "这段时间没有记录" : "正在读取日志…").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) { table; hours; pairs; notes }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 切换时间段、或每轮测完后重新统计
        .task(id: Query(range: range, from: from, to: Stats.dayString(to), run: m.nextRun, names: m.nodes.map { $0.name + "|" + $0.serverKey })) {
            let p = period, nodes = m.nodes
            let r = await Task.detached(priority: .userInitiated) { Result { try Stats.load(from: p.0, to: p.1, nodes: nodes) } }.value
            guard !Task.isCancelled else { return }
            switch r {
            case .success(let v): report = v; error = ""
            case .failure(let e): report = Report(); error = e.localizedDescription
            }
            loaded = true
        }
    }

    private func ms(_ v: Double?) -> String { v.map { String(format: "%.0f ms", $0) } ?? "–" }
    private func two(_ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(a); if !b.isEmpty { Text(b).font(.caption).foregroundStyle(.secondary) } }.monospacedDigit().lineLimit(1)
    }
    private func percent(_ v: Double) -> String { v > 0 && v < 0.01 ? "<1%" : v < 1 && v > 0.99 ? "99%" : String(format: "%.0f%%", v * 100) }
    private func names(_ id: String) -> String {
        guard let r = rows.first(where: { $0.id == id }) else { return id }
        return rows.filter { $0.node == r.node }.count > 1 ? "\(r.node)（\(r.server)）" : r.node   // 同名的带上地址
    }

    private var table: some View {
        Table(rows) {
            TableColumn("节点") { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.node).fontWeight(.medium)
                    Text(r.server).font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1).frame(height: 40).help(r.node + "\n" + r.server)
            }.width(min: 110, ideal: 150)
            TableColumn("平均速度") { r in two(r.avgSpeed.map { String(format: "%.1f Mbps", $0) } ?? "–", "测 \(r.speedTests) 次") }.width(min: 80, ideal: 88)
            TableColumn("平均延迟") { r in two(ms(r.avgDelay), "测 \(r.tests) 次") }.width(min: 80, ideal: 88)
            TableColumn("延迟中位数") { r in Text(ms(r.medianDelay)).monospacedDigit() }.width(min: 66, ideal: 76)
            TableColumn("延迟 P95") { r in Text(ms(r.p95Delay)).monospacedDigit().help("95% 的测量不超过这个延迟") }.width(min: 60, ideal: 64)
            TableColumn("断连") { r in
                two("\(r.drops) 次", r.downTests == 0 ? "" : "约 \(r.downTests) 分钟").foregroundStyle(r.drops > 0 ? Color.red : Color.primary)
            }.width(min: 70, ideal: 84)
            TableColumn("覆盖率") { r in
                Text(r.coverage.map(percent) ?? "–").monospacedDigit().help("应有 \(r.spanMinutes) 分钟，有记录 \(r.minutes) 分钟")
            }.width(min: 44, ideal: 50)
        }
        .scrollDisabled(true)
        .frame(height: CGFloat(rows.count) * 48 + 34)
    }

    /// 每条线路一行、每小时一格，颜色越深断连越多，格子里的数字是断连比例
    private var hours: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("各时段断连比例（%）").font(.headline)
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                GridRow {
                    Text("").frame(width: 120)
                    ForEach(0..<24, id: \.self) { Text(String($0)).font(.caption2).foregroundStyle(.secondary).monospacedDigit().frame(maxWidth: .infinity) }
                }
                ForEach(rows) { r in
                    GridRow {
                        Text(names(r.id)).font(.callout).lineLimit(1).frame(width: 120, alignment: .leading).help(names(r.id))
                        ForEach(0..<24, id: \.self) { cell(r, $0) }
                    }
                }
            }
            Text("灰色为没有断连，空框为没有数据。指向格子可看次数。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func cell(_ r: NodeStats, _ i: Int) -> some View {
        let h = r.hours[i], v = h.rate
        let tip = "\(names(r.id)) · \(i) 点：" + (v == nil ? "没有数据" : "测 \(h.tests) 次，断连 \(h.down) 次" + (h.down > 0 ? "（\(percent(v!))）" : ""))
        return ZStack {
            if let v {
                RoundedRectangle(cornerRadius: 3).fill(h.down > 0 ? Color.red.opacity(0.15 + 0.5 * v) : Color.gray.opacity(0.15))
                if h.down > 0 { Text(percent(v).replacingOccurrences(of: "%", with: "")).font(.caption2).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7) }
            } else { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.gray.opacity(0.2)) }
        }
        .frame(maxWidth: .infinity).frame(height: 24).contentShape(Rectangle())
        .help(tip).accessibilityElement(children: .ignore).accessibilityLabel(tip)
    }

    @ViewBuilder private var pairs: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("同时断连").font(.headline)
            if report.pairs.isEmpty {
                Text("没有可比较的断连：需要至少两条线路同时在监控，且其中有断连。").font(.callout).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                    GridRow { Text("线路"); Text("任一断连"); Text("同时断连"); Text("比例") }.font(.caption).foregroundStyle(.secondary)
                    ForEach(report.pairs) { p in
                        GridRow {
                            Text(names(p.a) + " 与 " + names(p.b)).lineLimit(1)
                            Text("\(p.either) 轮"); Text("\(p.both) 轮"); Text(percent(p.rate)).fontWeight(.medium)
                        }.font(.callout).monospacedDigit()
                    }
                }
                Text("比例越高，这两条线路越不适合互为备用。只比较两条都测到结果的轮次。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var notes: some View {
        Text("每分钟测一次延迟，开启自动测速时每 \(Probe.speedEvery) 分钟测速一次。延迟的两个目标都连不上才算断连，连续失败算一次。本机断网和监控程序出错不计入。延迟和速度只算成功的测量。覆盖率是从该线路在这段时间的第一条记录算起，有记录的分钟所占比例；电脑睡眠、退出程序或停止监控都会留下空缺。")
            .font(.caption).foregroundStyle(.secondary)
    }
}
