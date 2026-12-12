import Foundation

/// 界面上的一行：一组应当一起结束的进程。
public struct CleanItem: Identifiable {
    public enum Kind: String, CaseIterable {
        case devServer, browser, leftover, app, session
    }

    public let kind: Kind
    public let root: Proc
    public let procs: [Proc]
    public let title: String
    public let detail: String
    /// 清掉没有副作用：查不到任何人或程序还在用它。只有这样的才自动勾选。
    public var recommended: Bool
    /// 为什么可以放心清，或者为什么没有自动勾选。
    public var note: String?
    /// 「始终保留」名单用的稳定标识，重启后仍然有效。
    public let keepKey: String

    public var id: Proc.ID { root.id }
    public var memory: UInt64 { procs.reduce(0) { $0 + $1.memory } }
    public var cpu: Double { procs.reduce(0) { $0 + $1.cpu } }
    public var ports: [UInt16] { Array(Set(procs.flatMap(\.ports))).sorted() }
}

/// Claude 会话的标题与最后活动时间。
public struct SessionInfo {
    public var title: String?
    public var lastActivity: Date?
    public init(title: String? = nil, lastActivity: Date? = nil) { self.title = title; self.lastActivity = lastActivity }
}

public struct Classifier {
    /// 刚启动的东西多半正在用，不自动清理。
    public static let graceMinutes = 30.0
    public static let busyCPU = 10.0

    let procs: [Proc]
    let byPID: [Int32: Proc]
    /// 从连接的客户端一侧查：哪个进程持有这条连接。
    let clients: [Proc.Link: Int32]
    let children: [Int32: [Proc]]
    let protected: Set<Int32>
    let sessions: [String: SessionInfo]
    let keep: Set<String>
    let now: Date
    let uid: UInt32

    public init(procs: [Proc], servicePIDs: Set<Int32>, sessions: [String: SessionInfo] = [:],
                keep: Set<String> = [], selfPID: Int32 = getpid(), now: Date = Date(), uid: UInt32 = getuid()) {
        self.procs = procs
        self.sessions = sessions
        self.keep = keep
        self.now = now
        self.uid = uid
        byPID = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        clients = Dictionary(procs.flatMap { p in p.links.map { ($0, p.pid) } }, uniquingKeysWith: { a, _ in a })
        children = Dictionary(grouping: procs.filter { $0.pid != $0.ppid }, by: \.ppid)

        // 保护：launchd 服务及其全部子进程，以及本程序自己和它的所有上级。
        var safe = Set<Int32>()
        var stack = Array(servicePIDs)
        while let pid = stack.popLast() {
            if safe.insert(pid).inserted { stack += (children[pid] ?? []).map(\.pid) }
        }
        var cur: Int32? = selfPID
        while let pid = cur, pid > 1, safe.insert(pid).inserted || pid == selfPID { cur = byPID[pid]?.ppid }
        protected = safe
    }

    public func items() -> [CleanItem] {
        var claimed = Set<Int32>()
        var out: [CleanItem] = []
        var idleBrowsers = Set<Int32>()

        func add(_ kind: CleanItem.Kind, root: Proc, title: String, detail: String, key: String,
                 recommend: Bool, note: String? = nil) {
            let members = tree(root, includeAgents: kind == .session).filter { !claimed.contains($0.pid) }
            guard !members.isEmpty else { return }
            members.forEach { claimed.insert($0.pid) }
            var item = CleanItem(kind: kind, root: root, procs: members, title: title, detail: detail,
                                 recommended: recommend, note: note, keepKey: "\(kind.rawValue)|\(key)")
            if keep.contains(item.keepKey) {
                item.recommended = false
                item.note = "已设为始终保留"
            } else if item.recommended {
                let reason = holdReason(item, ignoring: idleBrowsers)
                item.recommended = reason == nil
                item.note = reason ?? Self.safeNote(kind)
            }
            if kind == .browser, item.recommended { idleBrowsers.formUnion(members.map(\.pid)) }
            out.append(item)
        }

        let mine = procs.filter { $0.uid == uid && !protected.contains($0.pid) }

        // 浏览器要先判断：只被闲置浏览器连着的服务器，不算有人在用
        for p in mine where isAutomationBrowser(p) && !claimed.contains(p.pid) {
            let headless = p.args.contains { $0.hasPrefix("--headless") } || p.name.contains("headless")
            let profile = Self.option("--user-data-dir", in: p.args) ?? ""
            let origin = Agent.browserOrigin(profile + " " + p.cwd + "/ " + p.path).map { "由 \($0) 启动，" } ?? ""
            add(.browser, root: p, title: headless ? "无头浏览器（没有界面）" : "自动化浏览器", detail: origin + p.name,
                key: p.path + "|" + profile, recommend: true)
        }
        for p in mine where isDevServer(p) && !claimed.contains(p.pid) {
            let root = devRoot(of: p)
            let server = tree(root).first { !$0.ports.isEmpty } ?? p
            let dir = server.cwd.isEmpty ? root.cwd : server.cwd
            add(.devServer, root: root, title: Self.projectName(dir), detail: Self.shorten(root.command),
                key: dir + "|" + root.command, recommend: true)
        }
        for p in mine where isOrphan(p) && !claimed.contains(p.pid) {
            guard let known = leftoverKind(p) else { continue }
            add(.leftover, root: p, title: known.title, detail: Self.shorten(p.command),
                key: p.cwd + "|" + p.command, recommend: known.sure,
                note: known.sure ? nil : "可能是还没跑完的后台任务，请自行判断")
        }
        for p in mine where isSession(p) && !claimed.contains(p.pid) {
            let info = sessionInfo(p), tool = agent(p)?.name ?? p.name, project = Self.projectName(p.cwd)
            add(.session, root: p, title: info?.title ?? "\(tool) · \(project)", detail: info?.title == nil ? "" : "\(tool) · \(project)",
                key: tool + "|" + (Self.sessionIDs(p).first ?? p.cwd), recommend: false,
                note: info?.lastActivity == nil && isOrphan(p) ? "启动它的终端已关闭，多半是残留" : idleNote(info?.lastActivity))
        }
        return out.sorted { $0.memory > $1.memory }
    }

    // MARK: 为什么先不清

    private static func safeNote(_ kind: CleanItem.Kind) -> String {
        switch kind {
        case .devServer: return "可放心清理：没有页面连着它，也没有终端或会话在用"
        case .browser: return "可放心清理：没有程序在控制它"
        default: return "可放心清理：启动它的程序已经退出"
        }
    }

    /// 任何一条成立，都说明清掉它可能影响到正在进行的事。`ignoring`：本身也要被清掉的闲置浏览器。
    private func holdReason(_ item: CleanItem, ignoring: Set<Int32>) -> String? {
        let minutes = (now.timeIntervalSince1970 - item.root.start) / 60
        if minutes < Self.graceMinutes { return "刚启动不久，可能还在用" }
        if item.cpu >= Self.busyCPU { return "正占用 CPU \(Int(item.cpu))%，可能在干活，也可能卡死了" }
        if item.kind == .devServer, let reason = activeSession(in: item) { return reason }
        if let reason = launcherReason(item.root) { return reason }
        return connectionReason(item, ignoring: ignoring)
    }

    /// 启动它的程序还在不在。后台任务一退出，Claude 会话会被唤醒处理，所以不能当作没有影响。
    private func launcherReason(_ root: Proc) -> String? {
        var cur = byPID[root.ppid], launcher: String?, hops = 0
        while let c = cur, c.pid > 1, hops < 64 {
            if let a = agent(c) {
                return "\(a.name) 会话\(sessionInfo(c)?.title.map { "「\($0)」" } ?? "")还管着它，停掉会惊动那个会话"
            }
            // login 只是终端的外壳，它的上级没了就说明终端窗口早已关闭
            // 能说出是哪个 App 最好，说不出就报最近的那个进程
            if isInsideApp(c) { launcher = displayName(c) } else if c.name != "login" { launcher = launcher ?? c.name }
            cur = byPID[c.ppid]; hops += 1
        }
        return launcher.map { "启动它的 \($0) 还开着" }
    }

    private func displayName(_ p: Proc) -> String {
        guard isInsideApp(p), let r = p.path.range(of: ".app/") else { return p.name }
        return (String(p.path[..<r.lowerBound]) as NSString).lastPathComponent
    }

    private func connectionReason(_ item: CleanItem, ignoring: Set<Int32>) -> String? {
        let ports = Set(item.ports), own = Set(item.procs.map(\.pid))
        for p in item.procs {
            for link in p.links where ports.contains(link.local) {
                guard let client = clients[.init(local: link.remote, remote: link.local)] else { return "有其他设备或程序正连着它" }
                if own.contains(client) || ignoring.contains(client) { continue }
                return item.kind == .browser ? "有程序正在控制它" : "\(byPID[client].map(displayName) ?? "有程序") 正连着它"
            }
        }
        return nil
    }

    /// 服务所在的项目，是否有一个 30 分钟内还活跃的会话。查不到活跃时间的，宁可当作在用。
    private func activeSession(in item: CleanItem) -> String? {
        let dirs = Set(item.procs.map(\.cwd))
        for p in procs where isSession(p) && !p.cwd.isEmpty && p.cwd != NSHomeDirectory() && p.cwd != "/" {
            let info = sessionInfo(p)
            if let last = info?.lastActivity, now.timeIntervalSince(last) >= Self.graceMinutes * 60 { continue }
            let used = dirs.contains { dir in
                if dir == p.cwd { return true }
                guard dir.hasPrefix(p.cwd + "/") else { return false }
                // 会话在仓库根目录、服务在另一个 worktree 里，算两个不同的任务
                return !dir.dropFirst(p.cwd.count).contains("/worktrees/")
            }
            if used {
                guard let title = info?.title else { return "有 \(agent(p)?.name ?? "助手") 会话正开在这个项目里" }
                return "Claude 会话「\(title)」刚刚还在用这个项目"
            }
        }
        return nil
    }

    private func idleNote(_ last: Date?) -> String {
        guard let last else { return "不清楚上次使用时间" }
        let s = now.timeIntervalSince(last)
        return s < 30 * 60 ? "正在使用" : "已闲置 \(Self.duration(s))"
    }

    // MARK: 进程树

    func tree(_ root: Proc, includeAgents: Bool = false) -> [Proc] {
        var out: [Proc] = [], stack = [root], seen = Set<Int32>()
        while let p = stack.popLast() {
            guard seen.insert(p.pid).inserted, p.uid == uid, !protected.contains(p.pid) else { continue }
            if !includeAgents, p.pid != root.pid, isAgent(p) { continue }
            out.append(p)
            stack += children[p.pid] ?? []
        }
        return out
    }

    /// 从服务进程往上找到启动它的 npm / npx / `bash -c`，从根上结束才不会被重新拉起。
    private func devRoot(of p: Proc) -> Proc {
        var root = p
        while let up = byPID[root.ppid], up.uid == uid, !protected.contains(up.pid), !isAgent(up),
              isDevServer(up) || isPackageRunner(up) || isOneShotShell(up) { root = up }
        return root
    }

    private func isOrphan(_ p: Proc) -> Bool { p.ppid == 1 }

    // MARK: 识别

    static let runtimes: Set<String> = ["node", "bun", "deno", "ruby", "php", "workerd", "hugo"]

    private func isRuntime(_ p: Proc) -> Bool {
        Self.runtimes.contains(p.name) || p.name.lowercased().hasPrefix("python")
    }

    /// Jupyter 的内核里有没保存的变量，不碰。
    private func isNotebook(_ p: Proc) -> Bool { p.command.contains("jupyter") || p.command.contains("ipykernel") }

    /// App 自带的 node / python（比如 ChatGPT.app 里的）不归我们管；系统的 Python.app 除外。
    private func isInsideApp(_ p: Proc) -> Bool {
        p.path.contains(".app/Contents/") && !p.path.contains("Python.framework/") && !p.path.contains("Python3.framework/")
    }

    static let devPattern = try! NSRegularExpression(pattern: [
        #"\bnext-server\b"#, #"\bnext(\.js)? (dev|start)\b"#, #"/\.bin/(next|nuxt|astro|remix|expo|serve|vinxi)\b"#,
        #"\bvite(\.js)?\b(?! build)"#, #"webpack-dev-server|\bwebpack serve\b"#, #"\b(nuxt|nuxi|astro|remix|react-router|wrangler|netlify|vercel|convex) dev\b"#,
        #"\bgatsby develop\b"#, #"react-scripts(/scripts/|\s+)start"#, #"vue-cli-service serve"#, #"\bng serve\b"#,
        #"\b(expo|react-native|docusaurus) start\b"#, #"\bstorybook\b(?! build)"#, #"\bworkerd\b"#,
        #"\b(http-server|live-server|json-server|browser-sync|nodemon|ts-node-dev)\b"#, #"\btsx(/dist/\S+)? watch\b"#,
        #"\b(prisma|drizzle-kit) studio\b"#, #"\b(npm|pnpm|yarn|bun)(\s+run|\s+exec)?\s+(dev|start|serve|preview)\b"#,
        #"\b(uvicorn|gunicorn|hypercorn|streamlit|gradio)\b"#, #"\bfastapi (dev|run)\b"#, #"\bflask\b.* run\b"#,
        #"manage\.py runserver"#, #"-m http\.server"#, #"\brails s(erver)?\b|\bpuma\b"#, #"\bartisan serve\b|\bphp -S\b"#, #"\bhugo server\b"#,
    ].joined(separator: "|"))

    static let buildOutput = ["/target/debug/", "/target/release/", "/go-build", "/.build/"]

    func isDevServer(_ p: Proc) -> Bool {
        guard !isAgent(p), !isInsideApp(p), !isNotebook(p) else { return false }
        if isRuntime(p) {
            if Self.matches(Self.devPattern, p.command) { return true }
            return !p.ports.isEmpty && !(isMCP(p) && hasLiveAgent(p))
        }
        // 自己编译出来的 Go / Rust / Swift 服务
        return !p.ports.isEmpty && Self.buildOutput.contains { p.path.contains($0) }
    }

    private static let runnerPattern = try! NSRegularExpression(
        pattern: #"(^|/)(npm|npx|pnpm|pnpx|yarn|bunx|corepack|turbo|concurrently|uv)(-cli)?(\.c?js)?(\s|$)"#)

    private func isPackageRunner(_ p: Proc) -> Bool {
        if p.name == "uv" || p.name == "make" { return true }
        // 只看前两个参数，避免路径里碰巧出现 npm 的脚本被误认
        return isRuntime(p) && Self.matches(Self.runnerPattern, p.args.prefix(2).joined(separator: " "))
    }

    /// `bash -c '…'` 这种一次性的壳；用户自己开着的交互式终端不算。
    private func isOneShotShell(_ p: Proc) -> Bool {
        ["sh", "bash", "zsh", "dash"].contains(p.name)
            && p.args.dropFirst().prefix(3).contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("c") }
    }

    func agent(_ p: Proc) -> Agent? {
        let runtime = isRuntime(p)
        return Agent.all.first { $0.matches(p, isRuntime: runtime) }
    }

    /// 编程助手本体。清理开发服务时绝不顺带结束它们。
    func isAgent(_ p: Proc) -> Bool { agent(p) != nil }

    private func hasLiveAgent(_ p: Proc) -> Bool {
        var cur = byPID[p.ppid], hops = 0
        while let c = cur, c.pid > 1, hops < 64 {
            if isAgent(c) { return true }
            cur = byPID[c.ppid]; hops += 1
        }
        return false
    }

    /// 用户正在（或曾经）对话的助手会话；被别的助手拉起来的子助手算在上级里。
    func isSession(_ p: Proc) -> Bool {
        p.uid == uid && isAgent(p) && !Agent.isService(p) && !hasLiveAgent(p)
    }

    private static let mcpPattern = try! NSRegularExpression(
        pattern: #"(^|[/@\s_.-])mcp([/@\s_.-]|$)|modelcontextprotocol"#, options: .caseInsensitive)
    private func isMCP(_ p: Proc) -> Bool { Self.matches(Self.mcpPattern, p.command) }

    static let browserNames: Set<String> = [
        "Google Chrome", "Google Chrome for Testing", "Google Chrome Canary", "Chromium", "chrome", "chrome-headless-shell",
        "headless_shell", "Microsoft Edge", "Brave Browser", "firefox",
    ]

    public func isAutomationBrowser(_ p: Proc) -> Bool {
        guard Self.browserNames.contains(p.name), !p.args.contains(where: { $0.hasPrefix("--type=") }) else { return false }
        if p.name.contains("headless") || p.name.contains("for Testing") { return true }
        if p.path.contains("ms-playwright") || p.path.contains("/puppeteer/") { return true }
        if p.args.contains(where: { $0.hasPrefix("--headless") || $0 == "--remote-debugging-pipe" }) { return true }
        // 用户日常的浏览器不会指定配置目录；指定了临时目录，或者同时开着调试接口的，就是自动化用的
        guard let dir = Self.option("--user-data-dir", in: p.args) else { return false }
        if !dir.contains("/Library/Application Support/"),
           p.args.contains(where: { $0.hasPrefix("--remote-debugging-") || $0 == "--enable-automation" }) { return true }
        return ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"].contains { dir.hasPrefix($0) }
            || dir.contains("ms-playwright")
    }

    /// 这个进程属于某个自动化浏览器，不能算到用户自己的浏览器头上。
    func hasAutomationAncestor(_ p: Proc) -> Bool {
        var cur: Proc? = p, hops = 0
        while let c = cur, c.pid > 1, hops < 64 {
            if isAutomationBrowser(c) { return true }
            cur = byPID[c.ppid]; hops += 1
        }
        return false
    }

    private static let watcherPattern = try! NSRegularExpression(
        pattern: #"\besbuild\b.*--(service|watch)|\btsc\b.*(--watch|-w\b)|\b(vitest|jest|playwright|chokidar|tailwindcss|postcss|rollup)\b"#)

    /// 父进程已经退出、没人管的进程。`sure` 表示能确定它是开发工具的残留。
    private func leftoverKind(_ p: Proc) -> (title: String, sure: Bool)? {
        if let app = quitDesktopApp(p) { return ("\(app) 退出后留下的进程", true) }
        if let a = agent(p) {
            // daemon 是有意常驻的；会话在「会话」一栏里单独列
            return Agent.isService(p) && !p.args.contains("daemon") ? ("脱离的 \(a.name) 后台服务", false) : nil
        }
        guard !isInsideApp(p), !isNotebook(p) else { return nil }
        if let shell = Agent.shellSnapshots.first(where: { p.command.contains($0.0) }) { return ("\(shell.1) 遗留的命令行", false) }
        if p.name == "esbuild" || (isRuntime(p) && Self.matches(Self.watcherPattern, p.command)) { return ("遗留的构建或测试进程", true) }
        if isRuntime(p) && isMCP(p) { return ("遗留的 MCP 服务", true) }
        if isRuntime(p) || isPackageRunner(p) { return ("脱离终端的 \(p.name) 脚本", false) }
        return nil
    }

    /// 属于某个助手类 App、而那个 App 已经退出的辅助进程，返回 App 名。
    /// 只认语言服务、Helper 和 node 这几种，避开更新程序之类本就该在 App 退出后运行的东西。
    private func quitDesktopApp(_ p: Proc) -> String? {
        guard isInsideApp(p), let r = p.path.range(of: ".app/") else { return nil }
        let name = displayName(p), bundle = p.path[..<r.upperBound]
        guard Agent.desktopApps.contains(name),
              p.name.hasPrefix("language_server") || p.name.contains("Helper") || isRuntime(p) else { return nil }
        return procs.contains { $0.path.hasPrefix(bundle + "Contents/MacOS/") } ? nil : name
    }

    // MARK: 会话

    public static func sessionIDs(_ p: Proc) -> [String] {
        [option("--session-id", in: p.args), option("--resume", in: p.args)].compactMap { $0 }
    }

    private func sessionInfo(_ p: Proc) -> SessionInfo? {
        Self.sessionIDs(p).lazy.compactMap { sessions[$0] }.first
    }

    // MARK: 文字

    static func option(_ name: String, in args: [String]) -> String? {
        for (i, a) in args.enumerated() {
            if a.hasPrefix(name + "=") { return String(a.dropFirst(name.count + 1)) }
            if a == name, i + 1 < args.count, !args[i + 1].hasPrefix("-") { return args[i + 1] }
        }
        return nil
    }

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// `…/shop/.claude/worktrees/foo` → `shop › foo`
    public static func projectName(_ dir: String) -> String {
        if dir.isEmpty { return "未知目录" }
        if dir == NSHomeDirectory() { return "个人目录" }
        if dir.contains("/Claude/scratch-workspaces/") { return "临时会话" }
        for mark in ["/.claude/worktrees/", "/.codex/worktrees/", "/.cursor/worktrees/", "/.worktrees/"] {
            if let r = dir.range(of: mark) {
                let repo = (String(dir[..<r.lowerBound]) as NSString).lastPathComponent
                let tree = dir[r.upperBound...].split(separator: "/").first.map(String.init) ?? ""
                return "\(repo) › \(tree)"
            }
        }
        return (dir as NSString).lastPathComponent
    }

    static func shorten(_ command: String) -> String {
        let parts = command.split(separator: " ").map { part -> String in
            part.hasPrefix("/") ? (String(part) as NSString).lastPathComponent : String(part)
        }
        return parts.joined(separator: " ")
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let m = max(0, Int(seconds / 60))
        if m < 60 { return "\(max(1, m)) 分钟" }
        if m < 48 * 60 { return "\(m / 60) 小时" }
        return "\(m / 1440) 天"
    }
}
