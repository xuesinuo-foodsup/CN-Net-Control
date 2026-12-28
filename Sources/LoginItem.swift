import ServiceManagement
import SwiftUI

/// 开机自启（登录时启动）。以系统设置里的状态为准，用户在那里关掉也能反映出来
@MainActor final class LoginItem: ObservableObject {
    static let shared = LoginItem()
    @Published private(set) var status = SMAppService.mainApp.status
    var on: Bool { status == .enabled }

    func refresh() { let s = SMAppService.mainApp.status; if s != status { status = s } }

    func set(_ v: Bool) {
        do {
            if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { if SMAppService.mainApp.status != .requiresApproval { Monitor.shared.notice = "设置开机自启失败：" + error.localizedDescription } }
        refresh()
        if v, status == .requiresApproval {
            Monitor.shared.notice = "请在“系统设置 → 通用 → 登录项”里允许 CN Net Control"
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    /// 首次运行时默认开启一次，之后由用户决定。只对装进“应用程序”的 App 生效，直接在安装包里打开或测试时不登记
    func enableOnce() {
        let d = UserDefaults.standard, key = "loginItemAsked"
        guard !d.bool(forKey: key), ProcessInfo.processInfo.environment["PROXYMONITOR_HOME"] == nil,
              Bundle.main.bundlePath.contains("/Applications/") else { return }
        d.set(true, forKey: key)
        if !on { set(true) }
    }
}

struct LoginToggle: View {
    @ObservedObject var item = LoginItem.shared
    var body: some View { Toggle("开机自启", isOn: Binding(get: { item.on }, set: { item.set($0) })) }
}
