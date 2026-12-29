import AppKit
import SwiftUI

/// 检查 GitHub 上有没有比自己新的 Release。只提示，不自动下载
@MainActor final class Updater: ObservableObject {
    static let shared = Updater()
    nonisolated static let repo = "xuesinuo-foodsup/CN-Net-Control"
    /// 总是指向最新的正式 Release
    nonisolated static func page(_ repo: String = repo) -> URL { URL(string: "https://github.com/\(repo)/releases/latest")! }
    /// 检查用的网址带上时间：GitHub 会把跳转结果缓存一小会儿，刚发布时不带会拿到旧的
    nonisolated static func fresh(_ repo: String = repo) -> URL { page(repo).appending(queryItems: [URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970)))]) }
    nonisolated static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    /// 可以升级到的版本号；没有新版或还没查到时为 nil
    @Published var latest: String?
    /// 最近一次检查的结果；latest 只在查成时更新，所以查失败不会让已有的新版提示消失
    enum Outcome: Equatable { case never, ok, failed }
    @Published private(set) var outcome = Outcome.never
    @Published private(set) var checkedAt: Date?
    @Published private(set) var checking = false
    private var timer: Timer?, next = Date.distantPast
    nonisolated static let interval: TimeInterval = 3600, retry: TimeInterval = 1800
    /// 换成假的来测试
    var fetch: () async -> URL? = { await Updater.resolve(Updater.fresh()) }

    /// 启动时查一次，之后每小时一次；没查成时半小时后再试；电脑唤醒后也查一次
    func start() {
        let t = Timer(timeInterval: 60, repeats: true) { _ in Task { @MainActor in await Updater.shared.tick() } }
        RunLoop.main.add(t, forMode: .common); timer = t
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            // 刚唤醒时网络还没接上，稍等再查
            Task { @MainActor in try? await Task.sleep(for: .seconds(20)); await Updater.shared.check() }
        }
        Task { await tick() }
    }
    private func tick() async { if Date() >= next { await check() } }

    /// 立刻检查。已经有一次在查时，等它的结果
    func check() async {
        if checking {
            while checking { try? await Task.sleep(for: .milliseconds(100)) }
            return
        }
        checking = true; defer { checking = false }
        let url = await fetch()
        checkedAt = Date(); outcome = url == nil ? .failed : .ok
        next = Date().addingTimeInterval(url == nil ? Self.retry : Self.interval)
        guard let url else { return }
        let v = Self.version(url).flatMap { Self.isNewer($0, than: Self.current) ? $0 : nil }
        if v != latest { latest = v }
    }
    /// 首页显示的一句话
    var summary: String {
        if checking { return "正在检查…" }
        let at = checkedAt.map { "（" + $0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened) + " 检查）" } ?? ""
        switch outcome {
        case .never: return "还没有检查"
        case .failed: return "连不上 GitHub" + at
        case .ok: return (latest.map { "有新版本 \($0)" } ?? "已是最新") + at
        }
    }
    /// 从状态栏菜单检查：菜单点完就收起了，用对话框告诉结果
    func checkAndTell() {
        Task {
            await check()
            let a = NSAlert()
            switch outcome {
            case .ok where latest != nil:
                a.messageText = "有新版本 \(latest!)"; a.informativeText = "当前版本 \(Self.current)"
                a.addButton(withTitle: "去下载"); a.addButton(withTitle: "以后再说")
            case .ok: a.messageText = "已是最新版本"; a.informativeText = "当前版本 \(Self.current)"
            default: a.messageText = "连不上 GitHub"; a.informativeText = "请检查网络后再试。"
            }
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn, outcome == .ok, latest != nil { download() }
        }
    }
    func download() { NSWorkspace.shared.open(Self.page()) }

    /// 最新 Release 的网址会跳转到带版本号的网址，取跳转后的地址。
    /// 不用 GitHub 的 API：它按出口 IP 限次数，多人共用一条代理线路时容易用完
    nonisolated static func resolve(_ url: URL) async -> URL? {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20); r.httpMethod = "HEAD"
        guard let (_, res) = try? await URLSession.shared.data(for: r), let h = res as? HTTPURLResponse, h.statusCode == 200 else { return nil }
        return h.url
    }
    /// 从 …/releases/tag/v1.26 取出 1.26。还没有 Release 时会跳到 …/releases，返回 nil
    nonisolated static func version(_ url: URL) -> String? {
        let p = url.pathComponents
        guard p.count >= 2, p[p.count - 2] == "tag", let t = p.last else { return nil }
        let v = t.lowercased().hasPrefix("v") ? String(t.dropFirst()) : t
        return numbers(v) == nil ? nil : v
    }
    /// 按数字逐段比较，1.10 比 1.9 新。认不出的版本号一律不算新
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        guard var x = numbers(a), var y = numbers(b) else { return false }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }
    private nonisolated static func numbers(_ v: String) -> [Int]? {
        let p = v.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return p.isEmpty || p.contains { $0 == nil || $0! < 0 } ? nil : p.compactMap { $0 }
    }
}

/// 窗口顶部的横幅，整条可以点击
struct Banner: View {
    let compact: Bool, icon: String, title: String, note: String, action: String, color: Color, help: String
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title).fontWeight(.semibold)
                if !compact, !note.isEmpty { Text(note).opacity(0.85) }
                Spacer(minLength: 0)
                Text(action).fixedSize()
                Image(systemName: "chevron.right").imageScale(.small)
            }
            .font(compact ? .system(size: 11) : .callout).lineLimit(1).foregroundStyle(.white)
            .padding(.horizontal, compact ? 8 : 16).padding(.vertical, compact ? 4 : 8)
            .background(RoundedRectangle(cornerRadius: compact ? 6 : 0).fill(color))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(title + "，" + action)
    }
}

/// 有新版本时出现，点击打开下载页面；没有新版本时不占位置
struct UpdateBanner: View {
    let compact: Bool
    @ObservedObject private var u = Updater.shared
    var body: some View {
        if let v = u.latest {
            Banner(compact: compact, icon: "arrow.down.circle.fill", title: "有新版本 \(v)", note: "当前 \(Updater.current)", action: "去下载",
                   color: .accentColor, help: "打开 GitHub 上的下载页面") { u.download() }
        }
    }
}

/// 找不到 Xray 核心时出现，装好 v2rayN 后几秒内自动消失
struct NoCoreBanner: View {
    let compact: Bool
    @ObservedObject private var net = NetStatus.shared
    var body: some View {
        if net.coreMissing {
            Banner(compact: compact, icon: "exclamationmark.triangle.fill", title: XrayCore.missing, note: "", action: "去下载",
                   color: Color(red: 0.76, green: 0.33, blue: 0), help: "打开 v2rayN 的下载页面") { NSWorkspace.shared.open(Updater.page("2dust/v2rayN")) }
        }
    }
}
