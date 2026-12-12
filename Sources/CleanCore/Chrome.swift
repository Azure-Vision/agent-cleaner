import AppKit
import Foundation
import ScriptingBridge

public struct ChromeTab: Identifiable, Hashable {
    public let id: String
    public let title: String
    public let url: String
    /// 是某个窗口当前正显示的标签页。
    public let active: Bool
    public init(id: String, title: String, url: String, active: Bool) {
        self.id = id; self.title = title; self.url = url; self.active = active
    }
}

public struct TabSuggestion: Identifiable {
    public let tab: ChromeTab
    /// 值得关的理由；nil 表示只是列出来。
    public let reason: String?
    /// 关掉不会丢任何东西，可以自动勾选。
    public let safe: Bool
    public var id: String { tab.id }
}

public enum ChromeError: LocalizedError {
    /// needsConsent：系统还没问过用户；notPermitted：用户拒绝过。
    case needsConsent, notPermitted, failed(String)
    public var errorDescription: String? {
        switch self {
        case .needsConsent: return "需要你允许清理大师读取 Chrome，才能列出标签页。"
        case .notPermitted: return "没有读取 Chrome 标签页的权限。请到「系统设置 › 隐私与安全性 › 自动化」里，允许清理大师控制 Google Chrome。"
        case .failed(let s): return "读取 Chrome 失败：\(s)"
        }
    }
}

public enum Chrome {
    public static let bundleID = "com.google.Chrome"

    /// 用户平时用的那个 Chrome。无头实例和它共用同一个 bundle id，所以只能按 pid 区分。
    public static func dailyPID(_ procs: [Proc]) -> Int32? {
        let rules = Classifier(procs: procs, servicePIDs: [])
        let byPID = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .map(\.processIdentifier)
            .first { pid in byPID[pid].map { !rules.isAutomationBrowser($0) } ?? false }
    }

    /// 打不开窗口的典型病因：系统里登记着一个自动化用的 Chrome，而用户自己的没在运行。
    /// 这时点图标只会激活那个没有界面的实例。
    public static func isBlocked(_ procs: [Proc]) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty && dailyPID(procs) == nil
    }

    /// 另开一个实例，绕过占位的无头 Chrome。
    public static func launchDaily() throws {
        try run("/usr/bin/open", ["-n", "-b", bundleID])
    }

    public static func tabs(pid: Int32) throws -> [ChromeTab] {
        try windows(pid).flatMap { w -> [ChromeTab] in
            let active = (w.value(forKey: "activeTabIndex") as? Int) ?? 1
            return rows(w).enumerated().map { i, r in ChromeTab(id: r.id, title: r.title, url: r.url, active: i + 1 == active) }
        }
    }

    /// 返回实际关掉的标签页 id。关之前核对网址没变，用户刚跳转到别处的页面不会被误关。
    @discardableResult
    public static func close(_ tabs: [ChromeTab], pid: Int32) throws -> Set<String> {
        guard !tabs.isEmpty else { return [] }
        let want = Dictionary(tabs.map { ($0.id, $0.url) }, uniquingKeysWith: { a, _ in a })
        var asked = Set<String>()
        for w in try windows(pid) {
            guard let list = w.value(forKey: "tabs") as? SBElementArray else { continue }
            for r in rows(w) where want[r.id] == r.url {
                // 按 id 而不是按位置定位，前面关掉几个也不会错位
                (list.object(withID: r.id) as? SBObject)?.perform(NSSelectorFromString("close"))
                asked.insert(r.id)
            }
        }
        // 页面可能弹出“确定离开吗”而没关成，以实际结果为准
        Thread.sleep(forTimeInterval: 0.3)
        return asked.subtracting(try self.tabs(pid: pid).map(\.id))
    }

    public static func reopen(_ urls: [String]) throws {
        let web = urls.filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
        // 用 -n 新起一个，它会把网址转交给正用着日常配置的那个 Chrome，不会误送给无头实例
        if !web.isEmpty { try run("/usr/bin/open", ["-n", "-b", bundleID, "--args"] + web) }
    }

    // MARK: 哪些标签页建议关

    /// `livePorts`：现在有服务在监听的本机端口。
    public static func suggest(_ tabs: [ChromeTab], livePorts: Set<UInt16>) -> [TabSuggestion] {
        // 同一网址留一个：优先留正显示着的
        var keeper: [String: String] = [:]
        for t in tabs where keeper[t.url] == nil || t.active { keeper[t.url] = t.id }

        return tabs.map { t in
            var reason: String?, safe = true
            if !t.active {
                if isBlank(t.url) {
                    reason = "空白页"
                } else if let port = localPort(t.url), !livePorts.contains(port) {
                    reason = "本地服务已停"
                } else if keeper[t.url] != t.id {
                    // 网址相同，内容未必相同：里面可能有没提交的文字
                    reason = "重复"
                    safe = false
                }
            }
            return TabSuggestion(tab: t, reason: reason, safe: reason != nil && safe)
        }
    }

    static func isBlank(_ url: String) -> Bool {
        ["", "about:blank", "chrome://newtab/", "chrome://new-tab-page/"].contains(url)
    }

    /// 本机开发页面的端口；不是本机地址则返回 nil。
    static func localPort(_ url: String) -> UInt16? {
        guard let c = URLComponents(string: url), let host = c.host?.lowercased(), c.scheme == "http" || c.scheme == "https",
              ["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "::1"].contains(host) || host.hasSuffix(".localhost") else { return nil }
        return UInt16(exactly: c.port ?? (c.scheme == "https" ? 443 : 80))
    }

    // MARK: 底层

    /// 弹出系统的授权提示，一直等到用户做出选择。
    public static func requestAccess(pid: Int32) { _ = permission(pid, ask: true) }

    private static func permission(_ pid: Int32, ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask)
    }

    /// 必须按 pid 定向。AppleScript 和 JXA 按 App 名找目标，同时有无头 Chrome 在跑时会连错实例。
    private static func windows(_ pid: Int32) throws -> [SBObject] {
        switch permission(pid, ask: false) {
        case noErr: break
        case OSStatus(errAEEventWouldRequireUserConsent): throw ChromeError.needsConsent
        case OSStatus(errAEEventNotPermitted): throw ChromeError.notPermitted
        case let code: throw ChromeError.failed("错误码 \(code)")
        }
        guard let app = SBApplication(processIdentifier: pid) else { throw ChromeError.failed("连接不上") }
        app.timeout = 20 * 60 // 单位是 1/60 秒
        guard let list = app.value(forKey: "windows") as? SBElementArray else { return [] }
        let out = list.get() as? [SBObject] ?? []
        if let e = app.lastError() { throw ChromeError.failed(e.localizedDescription) }
        return out
    }

    private static func rows(_ window: SBObject) -> [(id: String, title: String, url: String)] {
        guard let tabs = window.value(forKey: "tabs") as? SBElementArray else { return [] }
        func column(_ name: String) -> [String] { tabs.array(byApplying: NSSelectorFromString(name)).map { "\($0)" } }
        let ids = column("id"), titles = column("title"), urls = column("URL")
        // 读取途中标签页有增减就会对不齐，这时宁可不读
        guard ids.count == titles.count, ids.count == urls.count else { return [] }
        return ids.indices.map { (ids[$0], titles[$0], urls[$0]) }
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        try p.run()
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw ChromeError.failed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
