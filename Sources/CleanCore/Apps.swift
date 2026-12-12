import AppKit
import Foundation

/// 用户自己打开的普通 App。只列占内存多的，只做正常退出，从不强杀。
public enum Apps {
    public static let minimumMemory: UInt64 = 300 * 1_048_576
    /// 访达退出没有意义；退出 Claude 会连带中断所有会话。
    static let excluded: Set<String> = ["com.apple.finder", "com.anthropic.claudefordesktop"]

    public static func items(_ procs: [Proc], claimed: Set<Int32>) -> [CleanItem] {
        let byPID = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let children = Dictionary(grouping: procs, by: \.ppid)
        let rules = Classifier(procs: procs, servicePIDs: [])
        var used = claimed

        return NSWorkspace.shared.runningApplications.compactMap { app -> CleanItem? in
            guard app.activationPolicy == .regular, let root = byPID[app.processIdentifier], root.pid != getpid(),
                  !used.contains(root.pid), !rules.isAutomationBrowser(root),
                  let bundle = app.bundleURL?.path, !excluded.contains(app.bundleIdentifier ?? "") else { return nil }
            // 辅助进程有的是子进程，有的由 launchd 代为启动，后者按所在的 App 包归类
            var members: [Proc] = [], stack = [root] + procs.filter { $0.path.hasPrefix(bundle + "/") && !rules.hasAutomationAncestor($0) }
            while let p = stack.popLast() {
                guard used.insert(p.pid).inserted else { continue }
                members.append(p)
                stack += children[p.pid] ?? []
            }
            let item = CleanItem(kind: .app, root: root, procs: members, title: app.localizedName ?? root.name, detail: "",
                                 recommended: false, note: nil, keepKey: "app|\(app.bundleIdentifier ?? bundle)")
            return item.memory >= minimumMemory ? item : nil
        }
        .sorted { $0.memory > $1.memory }
    }

    /// 请 App 正常退出，返回到时还没退的（多半在等用户确认是否保存）。
    public static func quit(_ items: [CleanItem], patience: TimeInterval = 10) -> [CleanItem] {
        guard !items.isEmpty else { return [] }
        func running() -> Set<Proc.ID> { Set(ProcessTable.basicList().map(\.id)) }
        let now = running()
        for i in items where now.contains(i.root.id) { NSRunningApplication(processIdentifier: i.root.pid)?.terminate() }
        let deadline = Date().addingTimeInterval(patience)
        var left = items
        while !left.isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            let alive = running()
            left = left.filter { alive.contains($0.root.id) }
        }
        return left
    }
}
