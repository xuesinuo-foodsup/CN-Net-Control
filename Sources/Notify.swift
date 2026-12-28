import AppKit
import Combine
import UserNotifications

/// 决定何时提醒：变为不通过时提醒一次，之后反复检测都不再提醒，直到通过过一次为止。
/// 状态要稳定一段时间并复查一致才算数，因为换网和唤醒后 IPv6 地址要过几秒才拿到，期间会短暂误判
@MainActor final class IPv6Alert {
    private let delay: Double, store: UserDefaults
    private let recheck: () -> Check, post: (String) async -> Bool, clear: () -> Void
    private var pending: (light: Light, task: Task<Void, Never>)?
    private static let key = "ipv6Alerted"
    /// 已提醒过、还没恢复。存盘，重启 App 后也不重复提醒
    private var alerted: Bool { get { store.bool(forKey: Self.key) } set { store.set(newValue, forKey: Self.key) } }

    /// post 返回是否真的发出去了；没发出去（例如没有通知权限）就不算提醒过
    init(delay: Double, store: UserDefaults, recheck: @escaping () -> Check, post: @escaping (String) async -> Bool, clear: @escaping () -> Void) {
        self.delay = delay; self.store = store; self.recheck = recheck; self.post = post; self.clear = clear
    }

    func feed(_ light: Light) {
        if pending?.light == light { return }   // 同一状态反复检测，不重新计时
        pending?.task.cancel(); pending = nil
        // 断网或读不到设置时没有结论，保持原状
        guard (light == .red && !alerted) || (light == .green && alerted) else { return }
        pending = (light, Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.delay))
            if Task.isCancelled { return }
            self.pending = nil
            let now = self.recheck()
            guard now.light == light else { return }
            if light == .green { self.alerted = false; self.clear() } else if await self.post(now.detail) { self.alerted = true }
        })
    }
}

/// 系统通知
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private static let id = "ipv6"
    private var alert: IPv6Alert?, sub: AnyCancellable?
    var openMain: (() -> Void)?

    func start() {
        let c = UNUserNotificationCenter.current(); c.delegate = self
        // 测试实例用单独的记录，不影响正在使用的 App
        let test = ProcessInfo.processInfo.environment["PROXYMONITOR_HOME"] != nil
        let store = test ? UserDefaults(suiteName: "local.proxymonitor.test")! : .standard
        alert = IPv6Alert(delay: 10, store: store,
                          recheck: { .ipv6(NetInfo.local(), V2rayN.settings()) },
                          post: { await Self.post($0) },
                          clear: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.id]) })
        let net = NetStatus.shared
        sub = net.$info.combineLatest(net.$v2rayN).sink { [weak self] n, s in
            let l = Check.ipv6(n, s).light
            MainActor.assumeIsolated { self?.alert?.feed(l) }
        }
        // 首次启动就申请权限，免得第一次提醒被权限询问挡住
        // 用户点允许时如果已经处于错误状态，接着提醒
        Task {
            if (try? await c.requestAuthorization(options: [.alert, .sound])) == true { alert?.feed(net.ipv6Check.light) }
        }
    }

    private static func post(_ detail: String) async -> Bool {
        let c = UNUserNotificationCenter.current()
        guard await c.notificationSettings().authorizationStatus == .authorized else { return false }
        let n = UNMutableNotificationContent(); n.title = "IPv6 设置有误"; n.body = detail; n.sound = .default
        do { try await c.add(UNNotificationRequest(identifier: id, content: n, trigger: nil)); return true } catch { return false }
    }

    // App 在前台时也弹出
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
    // 点击通知打开主窗口
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async { await MainActor.run { openMain?() } }
}
