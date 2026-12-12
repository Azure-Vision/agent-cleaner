import Foundation

/// 一个命令行 AI 编程助手。新增支持时在 `all` 里加一行即可。
public struct Agent {
    public let name: String
    /// 可执行文件名或 argv[0] 的文件名。
    let binaries: Set<String>
    /// 有些助手其实是 node / python 在跑脚本，要看脚本路径才认得出来。
    var scripts: [String] = []
    /// 可执行文件所在路径的特征（自动更新的安装目录里，文件名常常只是版本号）。
    var paths: [String] = []

    public static let all: [Agent] = [
        Agent(name: "Claude", binaries: ["claude"], scripts: ["@anthropic-ai/claude-code/"], paths: ["/claude/versions/"]),
        Agent(name: "Codex", binaries: ["codex"], scripts: ["@openai/codex/"]),
        Agent(name: "Gemini", binaries: ["gemini"], scripts: ["@google/gemini-cli/", "/bin/gemini"]),
        Agent(name: "Cursor", binaries: ["cursor-agent"], scripts: ["/cursor-agent/versions/"], paths: ["/cursor-agent/versions/"]),
        Agent(name: "OpenCode", binaries: ["opencode"], scripts: ["/opencode-ai/", "/bin/opencode"]),
        Agent(name: "Copilot", binaries: ["copilot"], scripts: ["@github/copilot/", "/bin/copilot"]),
        Agent(name: "Qwen", binaries: ["qwen"], scripts: ["@qwen-code/qwen-code/", "/bin/qwen"]),
        Agent(name: "Amp", binaries: ["amp"], scripts: ["@sourcegraph/amp/", "/bin/amp"]),
        Agent(name: "Kiro", binaries: ["kiro-cli", "kiro-cli-chat"]),
        Agent(name: "Droid", binaries: ["droid"]),
        Agent(name: "Crush", binaries: ["crush"]),
        Agent(name: "Goose", binaries: ["goose"]),
        Agent(name: "Aider", binaries: ["aider"], scripts: ["/bin/aider"]),
        Agent(name: "Cline", binaries: ["cline"], scripts: ["/bin/cline"]),
    ]

    func matches(_ p: Proc, isRuntime: Bool) -> Bool {
        if binaries.contains(p.name) || paths.contains(where: p.path.contains) { return true }
        guard let first = p.args.first else { return false }
        // 改过进程标题的 node 程序，argv[0] 就是助手的名字
        if binaries.contains((first as NSString).lastPathComponent) { return true }
        guard isRuntime else { return false }
        // 只看解释器后面的第一个非选项参数，也就是脚本本身
        let script = p.args.dropFirst().first { !$0.hasPrefix("-") } ?? ""
        return scripts.contains { $0.hasSuffix("/") ? script.contains($0) : script.hasSuffix($0) }
    }

    /// 给别的程序当后台用的，不是用户在对话的会话。
    static func isService(_ p: Proc) -> Bool {
        let args = p.args.dropFirst()
        if args.contains(where: ["app-server", "exec-server", "mcp-server", "--chrome-native-host", "--acp"].contains) { return true }
        return args.prefix(2).contains(where: ["mcp", "daemon", "serve", "acp"].contains)
    }

    /// 自带助手的桌面 App（按 .app 的名字）。它们退出后偶尔会留下语言服务之类的进程。
    static let desktopApps: Set<String> = [
        "Antigravity", "Claude", "ChatGPT", "Codex", "Cursor", "Windsurf", "Kiro", "Trae", "Trae CN", "Qoder", "Zed",
        "Visual Studio Code", "Visual Studio Code - Insiders", "VSCodium",
    ]

    /// 各家执行命令前会先载入一份命令行环境快照，看到它就知道这个 shell 是谁开的。
    static let shellSnapshots = [("/.claude/shell-snapshots/", "Claude"), ("/.codex/shell_snapshots/", "Codex")]

    /// 从浏览器的配置目录看出是谁开的。
    static func browserOrigin(_ hint: String) -> String? {
        let known = [("/claude-", "Claude"), ("/.claude/", "Claude"), ("/.codex/", "Codex"), ("antigravity", "Antigravity"), ("/.cursor/", "Cursor"),
                     ("/.gemini/", "Gemini"), ("chrome-devtools-mcp", "chrome-devtools-mcp"), ("playwright", "Playwright"), ("puppeteer", "Puppeteer")]
        return known.first { hint.localizedCaseInsensitiveContains($0.0) }?.1
    }
}
