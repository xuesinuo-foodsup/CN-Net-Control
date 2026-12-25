// 直接驱动 Monitor 的开关逻辑，检查 caffeinate。用法见 README
import Foundation
@main struct T {
    static func caf() -> Int {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", String(getpid()), "-x", "caffeinate"]; p.standardOutput = o; try! p.run()
        return String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").count
    }
    @MainActor static func main() async {
        XrayCore.binary = URL(fileURLWithPath: CommandLine.arguments[1])
        var bad = false
        func check(_ n: String, _ want: Int) async {
            try? await Task.sleep(nanoseconds: 400_000_000)
            let c = caf(); print(c == want ? "PASS" : "FAIL", n, "caffeinate=\(c)"); if c != want { bad = true }
        }
        let m = Monitor.shared, ids = m.nodes.map(\.id)
        print(m.nodes.count == 2 && m.nodes.allSatisfy(\.enabled) ? "PASS" : "FAIL", "启动时全部开启")
        await check("启动后", 1)
        m.set(ids[0], false); await check("关掉一个", 1)
        m.set(ids[1], false); await check("关掉最后一个", 0)
        m.set(ids[1], true); await check("重新开启一个", 1)
        m.set(ids[0], true); await check("再开一个不重复启动", 1)
        m.setAll(false); await check("全部停止", 0)
        m.setAll(true); await check("全部开启", 1)
        m.remove(ids[0]); await check("删除一个", 1)
        m.remove(ids[1]); await check("删除最后一个", 0)
        m.shutdown(); exit(bad ? 1 : 0)
    }
}
