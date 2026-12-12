import XCTest
@testable import CleanCore

final class RulesTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var old: TimeInterval { now.timeIntervalSince1970 - 5 * 3600 }
    let node = "/opt/homebrew/bin/node"
    let repo = "/Users/me/code/Shop"

    func p(_ pid: Int32, _ ppid: Int32, _ path: String, _ args: String, cwd: String = "/Users/me/code/Shop", start: TimeInterval? = nil,
           uid: UInt32 = 501, cpu: Double = 0, ports: [UInt16] = [], links: [(UInt16, UInt16)] = []) -> Proc {
        Proc(pid: pid, ppid: ppid, uid: uid, start: start ?? old, path: path, args: args.split(separator: " ").map(String.init),
             cwd: cwd, memory: 100, cpu: cpu, ports: ports, links: links.map { Proc.Link(local: $0.0, remote: $0.1) })
    }

    func run(_ procs: [Proc], services: Set<Int32> = [], sessions: [String: SessionInfo] = [:], keep: Set<String> = [], selfPID: Int32 = 99999) -> [CleanItem] {
        Classifier(procs: procs, servicePIDs: services, sessions: sessions, keep: keep, selfPID: selfPID, now: now, uid: 501).items()
    }

    func testDevServerIsGroupedUpToItsShell() {
        let items = run([
            p(10, 1, "/usr/bin/login", "login", uid: 0),
            p(11, 10, "/bin/bash", "bash -c npx\u{a0}next"),
            p(12, 11, node, "npm exec next dev"),
            p(13, 12, node, "node /x/node_modules/.bin/next dev"),
            p(14, 13, node, "next-server (v16)", ports: [3000]),
        ])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .devServer)
        XCTAssertEqual(Set(items[0].procs.map(\.pid)), [11, 12, 13, 14])
        XCTAssertEqual(items[0].ports, [3000])
        XCTAssertTrue(items[0].recommended)
    }

    func testInteractiveShellIsNeverTouched() {
        let items = run([p(20, 1, "/bin/zsh", "-zsh"), p(21, 20, node, "npm run dev"), p(22, 21, node, "node vite", ports: [5173])])
        XCTAssertEqual(items.map(\.kind), [.devServer])
        XCTAssertEqual(Set(items[0].procs.map(\.pid)), [21, 22])
    }

    func testServerUnderClaudeDoesNotTakeClaudeDown() {
        let items = run([
            p(30, 1, "/x/claude.app/Contents/MacOS/claude", "/x/claude --output-format stream-json --resume=abc", cwd: "/elsewhere"),
            p(31, 30, node, "npm exec @foo/mcp@latest"),
            p(32, 30, "/bin/zsh", "/bin/zsh -c eval"),
            p(33, 32, node, "node vite", ports: [5173]),
        ])
        let dev = items.first { $0.kind == .devServer }
        XCTAssertEqual(Set(dev?.procs.map(\.pid) ?? []), [32, 33])
        let session = items.first { $0.kind == .session }
        XCTAssertEqual(Set(session?.procs.map(\.pid) ?? []), [30, 31])
        XCTAssertEqual(session?.recommended, false)
    }

    func testDevServerTreeSkipsNestedAgent() {
        let items = run([p(40, 1, node, "npm run dev"), p(41, 40, "/usr/local/bin/claude", "claude"), p(42, 41, node, "node worker")])
        XCTAssertEqual(items.first { $0.kind == .devServer }?.procs.map(\.pid), [40])
    }

    func testLaunchdServicesAndTheirChildrenAreProtected() {
        let items = run([p(50, 1, node, "node agent.mjs", ports: [8080]), p(51, 50, node, "node http-server")], services: [50])
        XCTAssertTrue(items.isEmpty)
    }

    func testOwnAncestorsAreProtected() {
        XCTAssertTrue(run([p(60, 1, node, "npm run dev"), p(61, 60, "/x/CleanMaster", "CleanMaster")], selfPID: 61).isEmpty)
    }

    func testOtherUsersAndAppInternalsAreIgnored() {
        XCTAssertTrue(run([
            p(70, 1, node, "node vite", uid: 0, ports: [1]),
            p(74, 1, "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", "ChatGPT"),
            p(71, 1, "/Applications/ChatGPT.app/Contents/Resources/bin/node", "node server.mjs", ports: [2]),
            p(72, 1, "/opt/homebrew/bin/postgres", "postgres -D data", ports: [5432]),
            p(73, 1, "/usr/bin/python3", "python3 -m jupyter lab", ports: [8888]),
        ]).isEmpty)
    }

    func testFreshOrBusyServerIsListedButNotRecommended() {
        let fresh = run([p(80, 1, node, "node vite", start: now.timeIntervalSince1970 - 120)])
        XCTAssertEqual(fresh.map(\.recommended), [false])
        XCTAssertNotNil(fresh[0].note)
        XCTAssertEqual(run([p(81, 1, node, "node vite", cpu: 95)]).map(\.recommended), [false])
    }

    func testServerInActivelyUsedProjectIsHeld() {
        func items(_ serverDir: String, idle: TimeInterval) -> CleanItem? {
            run([p(90, 1, "/x/claude", "claude --session-id=s1", cwd: repo), p(91, 1, node, "node vite", cwd: serverDir)],
                sessions: ["s1": SessionInfo(title: "改首页", lastActivity: now.addingTimeInterval(-idle))]).first { $0.kind == .devServer }
        }
        XCTAssertEqual(items(repo, idle: 60)?.recommended, false)
        XCTAssertEqual(items(repo + "/web", idle: 60)?.recommended, false)
        XCTAssertEqual(items(repo + "/.claude/worktrees/other", idle: 60)?.recommended, true)
        XCTAssertEqual(items(repo, idle: 7200)?.recommended, true)
    }

    func testBrowsers() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let items = run([
            p(100, 1, chrome, "Chrome --headless=new --remote-debugging-port=9333"),
            p(101, 100, "/Applications/Google Chrome.app/Contents/Frameworks/Helper", "Helper --type=renderer"),
            p(102, 1, chrome, "Chrome"),
            p(103, 1, chrome, "Chrome --remote-debugging-port=9222"),
            p(104, 1, chrome, "Chrome --user-data-dir=/private/tmp/x"),
        ])
        XCTAssertEqual(Set(items.map(\.root.pid)), [100, 104], "用户日常的 Chrome 即使开了调试端口也不能动")
        XCTAssertEqual(items.first { $0.root.pid == 100 }?.procs.count, 2)
    }

    func testLeftovers() {
        let items = run([
            p(110, 1, node, "node /x/.bin/foo-mcp"),
            p(111, 1, node, "node train.js"),
            p(112, 1, "/bin/zsh", "/bin/zsh -c source /Users/me/.claude/shell-snapshots/s.sh"),
            p(113, 1, "/bin/zsh", "/bin/zsh -c something"),
        ])
        let by = Dictionary(uniqueKeysWithValues: items.map { ($0.root.pid, $0.recommended) })
        XCTAssertEqual(by, [110: true, 111: false, 112: false], "用途不明的脚本、可能没跑完的后台任务，只列出不自动勾")
    }

    func testServerWithAnOpenPageIsNotAutoSelected() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let server = p(200, 1, node, "node vite", ports: [5173], links: [(5173, 60001)])
        let daily = run([server, p(201, 1, chrome, "Chrome", links: [(60001, 5173)])])
        XCTAssertEqual(daily.first?.recommended, false)
        XCTAssertEqual(daily.first?.note, "Google Chrome 正连着它")
        XCTAssertEqual(run([server]).first?.recommended, false, "查不到是谁连的（比如手机），也要当作有人在用")
        XCTAssertEqual(run([p(202, 1, node, "node vite", ports: [5173], links: [(60009, 443)])]).first?.recommended, true, "它自己往外的连接不算")

        let zombie = run([server, p(203, 1, chrome, "Chrome --headless", links: [(60001, 5173)])])
        XCTAssertEqual(zombie.map(\.recommended), [true, true], "只被闲置的无头浏览器连着，可以一起清")
        let driven = run([server, p(203, 1, chrome, "Chrome --headless", ports: [9333], links: [(60001, 5173), (9333, 60002)]),
                          p(204, 1, node, "node driver.js", links: [(60002, 9333)])])
        XCTAssertFalse(driven.contains(where: \.recommended), "浏览器正被脚本控制，它连着的服务器也在用")
    }

    func testRecognisesOtherAgents() {
        let items = run([
            p(300, 1, "/bin/zsh", "-zsh"),
            p(301, 300, "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex --full-auto"),
            p(302, 300, "/Users/me/.local/share/cursor-agent/versions/1/node", "/Users/me/.local/bin/cursor-agent --use-system-ca /Users/me/.local/share/cursor-agent/versions/1/index.js"),
            p(303, 300, node, "node --max-old-space-size=8192 /opt/homebrew/bin/gemini"), p(304, 303, node, "node /opt/homebrew/bin/gemini"),
            p(305, 300, "/opt/homebrew/Cellar/opencode/1/bin/opencode", "opencode"),
            p(306, 300, node, "node /opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"),
            p(307, 300, node, "node /Users/me/code/gemini/index.js"),
        ])
        XCTAssertEqual(items.map(\.kind), Array(repeating: .session, count: 5))
        XCTAssertEqual(Set(items.map(\.title)), ["Codex · Shop", "Cursor · Shop", "Gemini · Shop", "OpenCode · Shop"])
        XCTAssertFalse(items.contains(where: \.recommended))
        XCTAssertEqual(items.first { $0.root.pid == 303 }?.procs.count, 2, "Gemini 会自己再起一个子进程")
    }

    func testAgentServicesOfARunningAppAreLeftAlone() {
        let app = "/Applications/ChatGPT.app/Contents"
        XCTAssertTrue(run([
            p(310, 1, app + "/MacOS/ChatGPT", "ChatGPT"),
            p(311, 310, app + "/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex -c x=true app-server"),
            p(312, 311, node, "node /x/mcp.mjs"),
            p(313, 311, app + "/Resources/cua_node/bin/node", "node ./server.mjs", ports: [7000]),
        ]).isEmpty)
    }

    func testServersFromOtherAgents() {
        let codex = run([
            p(320, 1, "/x/codex", "codex -c a app-server", cwd: "/"), p(321, 320, "/bin/zsh", "zsh -lc npm"), p(322, 321, node, "npm run dev"),
        ]).first { $0.kind == .devServer }
        XCTAssertEqual(Set(codex?.procs.map(\.pid) ?? []), [321, 322])
        XCTAssertEqual(codex?.note, "Codex 会话还管着它，停掉会惊动那个会话")

        let ide = run([
            p(330, 1, "/Applications/Antigravity.app/Contents/MacOS/Antigravity", "Antigravity"),
            p(331, 330, "/bin/zsh", "/bin/zsh -i"), p(332, 331, node, "node vite"),
        ])
        XCTAssertEqual(ide.map(\.note), ["启动它的 Antigravity 还开着"])
        XCTAssertEqual(ide.map(\.recommended), [false])

        let sameProject = run([p(340, 1, "/bin/zsh", "-zsh"), p(341, 340, "/x/codex", "codex"), p(342, 1, node, "node vite")])
        XCTAssertEqual(sameProject.first { $0.kind == .devServer }?.recommended, false, "查不到 Codex 的活跃时间，宁可当作在用")
    }

    func testProcessesLeftByQuitApps() {
        let app = "/Applications/Antigravity.app/Contents"
        let server = p(350, 1, app + "/Resources/bin/language_server", "language_server")
        XCTAssertEqual(run([server]).map(\.title), ["Antigravity 退出后留下的进程"])
        XCTAssertEqual(run([server]).map(\.recommended), [true])
        XCTAssertTrue(run([server, p(351, 1, app + "/MacOS/Antigravity", "Antigravity")]).isEmpty, "App 还开着就不动")
        XCTAssertTrue(run([p(352, 1, app + "/Frameworks/Squirrel.framework/Resources/ShipIt", "ShipIt")]).isEmpty, "正在更新 App 的程序不能杀")
        let orphan = run([p(353, 1, "/x/codex", "codex app-server")])
        XCTAssertEqual(orphan.map(\.recommended), [false])
        XCTAssertTrue(run([p(354, 1, "/x/claude", "claude daemon run")]).isEmpty)
    }

    func testBrowsersOpenedByMCP() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let items = run([
            p(360, 1, chrome, "Chrome --remote-debugging-pipe --user-data-dir=/Users/me/.cache/chrome-devtools-mcp/chrome-profile"),
            p(361, 1, chrome, "Chrome --remote-debugging-port=9222 --user-data-dir=/Users/me/.gemini/antigravity-browser-profile"),
        ])
        XCTAssertEqual(Set(items.map(\.detail)), ["由 chrome-devtools-mcp 启动，Google Chrome", "由 Antigravity 启动，Google Chrome"])
        XCTAssertEqual(items.map(\.recommended), [true, true])
    }

    func testLauncherStillOpenIsNotAutoSelected() {
        let terminal = run([
            p(210, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", "Terminal"),
            p(211, 210, "/usr/bin/login", "login", uid: 0), p(212, 211, "/bin/zsh", "-zsh"), p(213, 212, node, "npm run dev"),
        ])
        XCTAssertEqual(terminal.first?.recommended, false)
        let session = run([p(220, 1, "/x/claude", "claude --session-id=s9", cwd: "/elsewhere"), p(221, 220, "/bin/zsh", "/bin/zsh -c eval"), p(222, 221, node, "node vite")],
                          sessions: ["s9": SessionInfo(title: "旧任务", lastActivity: now.addingTimeInterval(-90000))]).first { $0.kind == .devServer }
        XCTAssertEqual(session?.recommended, false)
        XCTAssertTrue(session?.note?.contains("旧任务") ?? false)
        let closed = run([p(230, 1, "/usr/bin/login", "login", uid: 0), p(231, 230, "/bin/bash", "bash -c x"), p(232, 231, node, "next-server")])
        XCTAssertEqual(closed.first?.recommended, true, "终端窗口早就关了")
    }

    func testKeepList() {
        let procs = [p(120, 1, node, "node vite")]
        let key = run(procs)[0].keepKey
        XCTAssertEqual(run(procs, keep: [key]).map(\.recommended), [false])
    }

    func testTabSuggestions() {
        func t(_ id: String, _ url: String, _ active: Bool = false) -> ChromeTab { ChromeTab(id: id, title: "", url: url, active: active) }
        let s = Chrome.suggest([
            t("1", "chrome://newtab/"), t("2", "chrome://newtab/", true), t("3", "http://localhost:3000/a"), t("4", "http://127.0.0.1:4000/"),
            t("5", "https://a.com/"), t("6", "https://a.com/", true), t("7", "https://localhost.evil.com/"), t("8", "http://localhost:3000/b", true),
        ], livePorts: [4000])
        XCTAssertEqual(s.filter { $0.reason != nil }.map(\.id), ["1", "3", "5"])
        XCTAssertEqual(s.filter(\.safe).map(\.id), ["1", "3"], "重复页可能有没提交的内容，不自动勾")
    }

    func testParsers() {
        XCTAssertEqual(ProcessTable.parseLaunchctl("PID\tStatus\tLabel\n814\t0\tcom.x.agent\n-\t0\tcom.y\n9\t0\tapplication.com.google.Chrome.1.2"), [814])
        let raw: [UInt8] = [2, 0, 0, 0] + Array("/bin/x\0\0\0x\0--a\0SECRET=1\0".utf8)
        XCTAssertEqual(ProcessTable.parseProcArgs(raw), ["x", "--a"], "不能把环境变量当成参数读出来")
        XCTAssertEqual(Classifier.projectName("/Users/me/Shop/.claude/worktrees/fix-a/web"), "Shop › fix-a")
    }
}
