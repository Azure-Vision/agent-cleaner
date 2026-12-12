import Foundation

/// 一次扫描的完整结果。
public struct Scan {
    public let items: [CleanItem]
    public let procs: [Proc]
    public let chromePID: Int32?
    public let chromeBlocked: Bool

    public var livePorts: Set<UInt16> { Set(procs.flatMap(\.ports)) }
}

public enum Cleaner {
    /// 测试用：设置环境变量 CLEANMASTER_SCOPE=目录 后，只认工作目录在其中的进程，碰不到别的东西，
    /// 并且假装已经过了一小时，不必真等半小时才能看到自动勾选。
    private static let scope = ProcessInfo.processInfo.environment["CLEANMASTER_SCOPE"]

    public static func scan(keep: Set<String>) -> Scan {
        var procs = ProcessTable.snapshot()
        if let scope { procs = procs.filter { $0.cwd == scope || $0.cwd.hasPrefix(scope + "/") } }
        let ids = Set(procs.flatMap(Classifier.sessionIDs))
        let items = Classifier(procs: procs, servicePIDs: ProcessTable.launchdServicePIDs(),
                               sessions: SessionStore.load(ids: ids), keep: keep,
                               now: Date().addingTimeInterval(scope == nil ? 0 : 3600)).items()
        let claimed = Set(items.flatMap(\.procs).map(\.pid))
        return Scan(items: items + Apps.items(procs, claimed: claimed), procs: procs, chromePID: Chrome.dailyPID(procs), chromeBlocked: scope == nil && Chrome.isBlocked(procs))
    }

    public static let supportDir: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CleanMaster")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    public static var logFile: URL { supportDir.appendingPathComponent("清理记录.log") }

    /// 记下清掉了什么、在哪个目录、原命令是什么，方便事后重新启动。
    public static func log(items: [CleanItem], tabs: [ChromeTab], date: Date = Date()) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var text = "== \(f.string(from: date))\n"
        for i in items { text += "进程  \(i.title)  \(format(i.memory))\n      cd '\(i.root.cwd)' && \(i.root.command)\n" }
        for t in tabs { text += "标签页  \(t.title)  \(t.url)\n" }
        if let h = try? FileHandle(forWritingTo: logFile) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(text.utf8))
        } else {
            try? Data(text.utf8).write(to: logFile)
        }
    }

    public static func format(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1000 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }
}
