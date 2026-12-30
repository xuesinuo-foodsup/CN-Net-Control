import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var m: Monitor
    @ObservedObject private var updater = Updater.shared
    @AppStorage(MenuBar.delayKey) private var showDelay = true
    @AppStorage(MenuBar.speedKey) private var showSpeed = true
    @AppStorage(MenuBar.ispKey) private var showISP = true
    @AppStorage(MainChart.key) private var chart = MainChart.day24.rawValue
    @AppStorage(Clarity.key) private var clarity = Clarity.standard.rawValue

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                section("测速") {
                    row("自动测速") {
                        Text(m.autoSpeed ? "每 \(Probe.speedEvery) 分钟测一次下载速度" + (m.active.isEmpty ? "" : String(format: "，约 %.1f GB/天", m.dailyGB)) : "已关闭，只测延迟")
                            .foregroundStyle(.secondary).monospacedDigit()
                        Spacer(minLength: 0)
                        Toggle("自动测速", isOn: $m.autoSpeed).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    row("每次下载") {
                        ForEach([1, 2, 5, 10, 25], id: \.self) { n in Chip(name: "\(n) MB", on: m.sizeMB == n) { m.sizeMB = n } }
                    }.disabled(!m.autoSpeed).opacity(m.autoSpeed ? 1 : 0.4)
                }
                section("状态栏") {
                    row("数值") {
                        Chip(name: "延迟", on: showDelay) { showDelay.toggle() }
                        Chip(name: "下载速度", on: showSpeed) { showSpeed.toggle() }
                            .disabled(!m.autoSpeed).opacity(m.autoSpeed ? 1 : 0.4).help(m.autoSpeed ? "" : "开启自动测速后才会显示")
                        Chip(name: "运营商", on: showISP) { showISP.toggle() }
                    }
                    row("指示灯") { ForEach(MenuBar.lights, id: \.key) { LightChip(name: $0.name, key: $0.key) } }
                }
                section("主窗口") {
                    row("延迟图") {
                        ForEach(MainChart.allCases, id: \.rawValue) { c in Chip(name: c.name, on: MainChart(stored: chart) == c) { chart = c.rawValue } }
                    }
                }
                section("悬浮窗") {
                    row("透明度") {
                        ForEach(Clarity.allCases, id: \.rawValue) { c in Chip(name: c.name, on: Clarity(stored: clarity) == c) { clarity = c.rawValue } }
                    }
                }
                section("程序") {
                    row("开机自启") {
                        Text("登录后自动打开悬浮窗").foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        LoginToggle().labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    row("版本") {
                        Text(Updater.current).monospacedDigit()
                        Text(updater.summary).foregroundStyle(updater.outcome == .failed && !updater.checking ? Color.red : Color.secondary).monospacedDigit().lineLimit(1)
                        Spacer(minLength: 0)
                        Button("检查更新") { Task { await updater.check() } }.disabled(updater.checking)
                    }
                    row("日志") {
                        Text("每天一个 CSV 文件，不含节点密钥").foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("打开日志文件夹") { NSWorkspace.shared.open(Files.logs) }
                    }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ rows: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.bottom, 4)
            rows()
        }.card()
    }
    /// 一行设置：左边是名称，右边的选项等宽铺满；行高一致
    private func row<C: View>(_ title: String, @ViewBuilder _ options: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
            options()
        }.frame(height: 26)
    }
}

/// 设置里统一的选项按钮：选中为强调色，高度固定、宽度均分
private struct Chip: View {
    let name: String, on: Bool, act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(name).font(.callout.weight(on ? .medium : .regular)).lineLimit(1)
                .foregroundStyle(on ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 一个指示灯是否放进状态栏
private struct LightChip: View {
    let name: String
    @AppStorage private var on: Bool
    init(name: String, key: String) { self.name = name; _on = AppStorage(wrappedValue: MenuBar.defaultOn(key), key) }
    var body: some View { Chip(name: name, on: on) { on.toggle() } }
}
