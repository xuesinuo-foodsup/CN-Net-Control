import AppKit
import SwiftUI

/// 检查 GitHub 上有没有比自己新的 Release。只提示，不自动下载
@MainActor final class Updater: ObservableObject {
    static let shared = Updater()
    nonisolated static let repo = "xuesinuo-foodsup/CN-Net-Control"
    /// 总是指向最新的正式 Release
    nonisolated static func page(_ repo: String = repo) -> URL { URL(string: "https://github.com/\(repo)/releases/latest")! }
    nonisolated static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    /// 可以升级到的版本号；没有新版或还没查到时为 nil
    @Published var latest: String?
    private var timer: Timer?, next = Date.distantPast, checking = false

    /// 启动时查一次，之后每 6 小时一次；没查成时半小时后再试
    func start() {
        let t = Timer(timeInterval: 60, repeats: true) { _ in Task { @MainActor in await Updater.shared.tick() } }
        RunLoop.main.add(t, forMode: .common); timer = t
        Task { await tick() }
    }
    private func tick() async {
        guard !checking, Date() >= next else { return }
        checking = true; defer { checking = false }
        guard let url = await Self.resolve(Self.page()) else { next = Date().addingTimeInterval(1800); return }
        next = Date().addingTimeInterval(6 * 3600)
        let v = Self.version(url).flatMap { Self.isNewer($0, than: Self.current) ? $0 : nil }
        if v != latest { latest = v }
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
