import AppKit
import CleanCore
import Observation

@MainActor @Observable
final class Model {
    private(set) var scan: Scan?
    private(set) var tabs: [TabSuggestion] = []
    private(set) var tabError: String?
    private(set) var tabsNeedConsent = false
    /// 扫描途中又有人要标签页时记下来，免得请求被丢掉。
    private var tabsWanted = false
    private(set) var busy: String?
    private(set) var message: String?
    private(set) var swap = SwapUsage.read()
    private(set) var lastClosedURLs: [String] = UserDefaults.standard.stringArray(forKey: "lastClosedURLs") ?? []
    private var keep = Set(UserDefaults.standard.stringArray(forKey: "keep") ?? [])
    /// 用户手动改过的勾选。重新扫描后仍然有效。
    private var itemChoice: [Proc.ID: Bool] = [:]
    private var tabChoice: [String: Bool] = [:]
    private var lastScan = Date.distantPast

    init() {
        Task {
            while true {
                if busy == nil { await refresh(includeTabs: false) }
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    // MARK: 读取

    var items: [CleanItem] { scan?.items ?? [] }
    func items(_ kind: CleanItem.Kind) -> [CleanItem] { items.filter { $0.kind == kind } }

    func isOn(_ i: CleanItem) -> Bool { itemChoice[i.id] ?? i.recommended }
    func isOn(_ t: TabSuggestion) -> Bool { tabChoice[t.id] ?? t.safe }
    func set(_ i: CleanItem, _ on: Bool) { itemChoice[i.id] = on; message = nil }
    func set(_ list: [TabSuggestion], _ on: Bool) { list.forEach { tabChoice[$0.id] = on }; message = nil }

    var chosenItems: [CleanItem] { items.filter(isOn) }
    var chosenTabs: [TabSuggestion] { tabs.filter(isOn) }
    var chosenMemory: UInt64 { chosenItems.reduce(0) { $0 + $1.memory } }
    var chosenCount: Int { chosenItems.count + chosenTabs.count }

    /// 菜单栏的「一键清理」只认推荐项，不受主窗口里手动勾选的影响。
    var recommended: [CleanItem] { items.filter(\.recommended) }
    var recommendedMemory: UInt64 { recommended.reduce(0) { $0 + $1.memory } }

    // MARK: 动作

    func refreshIfStale() async {
        if busy == nil, Date().timeIntervalSince(lastScan) > 5 { await refresh() }
    }

    func refresh(includeTabs: Bool = true) async {
        if includeTabs { tabsWanted = true }
        guard busy == nil else { return }
        busy = "正在扫描…"
        defer { busy = nil }
        await load()
    }

    private func load() async {
        let keep = keep
        let s = await Task.detached { Cleaner.scan(keep: keep) }.value
        scan = s
        swap = SwapUsage.read()
        lastScan = Date()
        itemChoice = itemChoice.filter { id, _ in s.items.contains { $0.id == id } }
        if tabsWanted { tabsWanted = false; await loadTabs(s) }
    }

    private func loadTabs(_ s: Scan) async {
        tabsNeedConsent = false
        guard let pid = s.chromePID else { tabs = []; tabError = nil; return }
        let ports = s.livePorts
        do {
            tabs = try await Task.detached { Chrome.suggest(try Chrome.tabs(pid: pid), livePorts: ports) }.value
            tabError = nil
        } catch {
            tabs = []
            tabError = error.localizedDescription
            if case ChromeError.needsConsent = error { tabsNeedConsent = true }
        }
        tabChoice = tabChoice.filter { id, _ in tabs.contains { $0.id == id } }
    }

    func allowTabs() async {
        guard let pid = scan?.chromePID else { return }
        await Task.detached { Chrome.requestAccess(pid: pid) }.value
        await refresh()
    }

    /// 丢掉手动改过的勾选，按最新情况只勾没有副作用的。
    func autoSelect() async {
        guard busy == nil else { return }
        itemChoice = [:]
        tabChoice = [:]
        await refresh()
        message = chosenCount == 0 ? "没有能放心自动清理的，其余的请自行判断" : "已自动勾选 \(Self.count(chosenItems, chosenTabs))，都可以放心清理"
    }

    static func count(_ items: [CleanItem], _ tabs: [TabSuggestion]) -> String {
        [items.isEmpty ? nil : "\(items.count) 组进程", tabs.isEmpty ? nil : "\(tabs.count) 个标签页"].compactMap { $0 }.joined(separator: "、")
    }

    func cleanChosen() async { await clean(chosenItems, chosenTabs) }

    func cleanRecommended() async {
        await refresh()
        await clean(recommended, tabs.filter(\.safe))
    }

    private func clean(_ items: [CleanItem], _ tabs: [TabSuggestion]) async {
        guard busy == nil else { return }
        guard !items.isEmpty || !tabs.isEmpty else { message = "很干净，没有需要清理的"; return }
        busy = "正在清理…"
        defer { busy = nil }

        var closed: [ChromeTab] = []
        var tabFailure: String?
        if let pid = scan?.chromePID, !tabs.isEmpty {
            let list = tabs.map(\.tab)
            do {
                let ids = try await Task.detached { try Chrome.close(list, pid: pid) }.value
                closed = list.filter { ids.contains($0.id) }
            } catch { tabFailure = error.localizedDescription }
        }

        // 标签页先关，再退 App：Chrome 自己也可能在要退出的名单里
        let apps = items.filter { $0.kind == .app }
        let targets = items.filter { $0.kind != .app }.flatMap(\.procs)
        let (result, waiting) = await Task.detached { (Terminator.terminate(targets), Apps.quit(apps)) }.value

        let alive = Set(result.survivors), stillOpen = Set(waiting.map(\.id))
        let done = items.filter { i in !stillOpen.contains(i.id) && !i.procs.contains { alive.contains($0.pid) } }
        let quitCount = apps.count - waiting.count
        Cleaner.log(items: done, tabs: closed)
        if !closed.isEmpty {
            lastClosedURLs = closed.map(\.url)
            UserDefaults.standard.set(lastClosedURLs, forKey: "lastClosedURLs")
        }

        var parts: [String] = []
        if !done.isEmpty { parts.append("释放约 \(Cleaner.format(done.reduce(0) { $0 + $1.memory }))") }
        if result.killed > 0 { parts.append("结束了 \(result.killed) 个进程") }
        if quitCount > 0 { parts.append("退出了 \(quitCount) 个 App") }
        if !closed.isEmpty { parts.append("关闭了 \(closed.count) 个标签页") }
        if !alive.isEmpty { parts.append("有 \(alive.count) 个进程没能结束") }
        if !waiting.isEmpty { parts.append(waiting.map(\.title).joined(separator: "、") + " 还没退出，可能在等你确认是否保存") }
        if let tabFailure { parts.append(tabFailure) }
        tabsWanted = true
        await load()
        message = parts.isEmpty ? "没有需要清理的" : parts.joined(separator: "；")
    }

    /// 结束占位的无头 Chrome（只动推荐清理的，刚启动的或正忙的留着），再打开用户自己的 Chrome。
    func repairChrome() async {
        guard busy == nil else { return }
        busy = "正在修复 Chrome…"
        defer { busy = nil }
        let blockers = items(.browser).filter(\.recommended)
        let targets = blockers.flatMap(\.procs)
        let keep = keep
        let outcome = await Task.detached { () -> String in
            _ = Terminator.terminate(targets)
            // 重新确认用户的 Chrome 确实没开着，避免多开一个实例
            if Cleaner.scan(keep: keep).chromePID == nil {
                do { try Chrome.launchDaily() } catch { return "Chrome 没能打开：\(error.localizedDescription)" }
                try? await Task.sleep(for: .seconds(3))
            }
            return "Chrome 已重新打开"
        }.value
        if !blockers.isEmpty { Cleaner.log(items: blockers, tabs: []) }
        tabsWanted = true
        await load()
        message = outcome
    }

    func reopenTabs() {
        do {
            try Chrome.reopen(lastClosedURLs)
            lastClosedURLs = []
            UserDefaults.standard.removeObject(forKey: "lastClosedURLs")
        } catch { message = error.localizedDescription }
    }

    func show(_ text: String) { message = text }

    func isKept(_ i: CleanItem) -> Bool { keep.contains(i.keepKey) }

    func toggleKeep(_ i: CleanItem) async {
        if keep.remove(i.keepKey) == nil { keep.insert(i.keepKey) }
        UserDefaults.standard.set(keep.sorted(), forKey: "keep")
        itemChoice[i.id] = nil
        await refresh(includeTabs: false)
    }

    func openLog() {
        if !FileManager.default.fileExists(atPath: Cleaner.logFile.path) { try? Data().write(to: Cleaner.logFile) }
        NSWorkspace.shared.open(Cleaner.logFile)
    }
}

struct SwapUsage {
    var used: UInt64 = 0
    var total: UInt64 = 0
    static func read() -> SwapUsage {
        var x = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &x, &size, nil, 0) == 0 else { return SwapUsage() }
        return SwapUsage(used: x.xsu_used, total: x.xsu_total)
    }
}
