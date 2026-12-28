import SwiftUI

struct StatsView: View {
    @ObservedObject var m: Monitor
    @AppStorage("statsRange") private var range = 7      // 0 表示自定义
    @State private var from = Stats.lastDays(7).0
    @State private var pickedTo: Date?                  // nil 表示今天，跨天后自动跟着走
    @State private var rows: [NodeStats] = []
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
                Table(rows) {
                    TableColumn("节点") { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.node).fontWeight(.medium)
                            Text(r.server).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }.width(min: 150, ideal: 190)
                    TableColumn("测速次数") { r in Text(r.speedTests, format: .number).monospacedDigit() }
                    TableColumn("平均速度") { r in Text(r.avgSpeed.map { String(format: "%.1f Mbps", $0) } ?? "–").monospacedDigit() }
                    TableColumn("延迟次数") { r in Text(r.tests, format: .number).monospacedDigit() }
                    TableColumn("平均延迟") { r in Text(r.avgDelay.map { String(format: "%.0f ms", $0) } ?? "–").monospacedDigit() }
                    TableColumn("断连次数") { r in
                        Text(r.drops, format: .number).monospacedDigit().foregroundStyle(r.drops > 0 ? Color.red : Color.primary)
                    }
                    TableColumn("断连时长") { r in Text(r.downTests == 0 ? "–" : "约 \(r.downTests) 分钟").monospacedDigit() }
                }
                Text("每分钟测一次延迟，每 \(Probe.speedEvery) 分钟测速一次。延迟的两个目标都连不上才算断连，连续失败算一次。本机断网和监控程序出错不计入。平均值只算成功的测量。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 切换时间段、或每轮测完后重新统计
        .task(id: Query(range: range, from: from, to: Stats.dayString(to), run: m.nextRun, names: m.nodes.map(\.name))) {
            let p = period, nodes = m.nodes
            let r = await Task.detached(priority: .userInitiated) { Result { try Stats.load(from: p.0, to: p.1, nodes: nodes) } }.value
            guard !Task.isCancelled else { return }
            switch r {
            case .success(let v): rows = v; error = ""
            case .failure(let e): rows = []; error = e.localizedDescription
            }
            loaded = true
        }
    }
}
