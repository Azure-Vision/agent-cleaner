<img src="docs/icon.png" width="128" alt="清理大师图标">

# 清理大师 · agent-cleaner

一键清理 AI 编程助手留下的进程。只在状态栏常驻，不占程序坞，也没有窗口。macOS 14 及以上，Apple 芯片和 Intel 都支持。

> A macOS menu bar app that finds and cleans up what AI coding agents leave behind: forgotten dev servers, headless browsers, orphaned MCP servers and stale Chrome tabs. It only pre-selects what is provably not in use. UI is in Chinese.

![清理大师](docs/screenshot.png)

Claude Code、Codex、Antigravity 这类助手干活时会开很多开发服务器和测试浏览器，用完常常忘了关。放上一天，一个 `next dev` 就可能占掉几十 GB 内存。

## 安装

**下载安装包：** [CleanMaster.dmg](https://github.com/Azure-Vision/agent-cleaner/releases/latest/download/CleanMaster.dmg)，打开后把「清理大师」拖进「应用程序」。

App 由 Story Engine Inc. 签名，并经过苹果公证。

**或者用命令安装：**

```bash
curl -fsSL https://github.com/Azure-Vision/agent-cleaner/releases/latest/download/CleanMaster.zip -o /tmp/CleanMaster.zip && ditto -xk /tmp/CleanMaster.zip /Applications && open /Applications/清理大师.app
```

更新也用这条命令，先退出正在运行的清理大师。

也可以自己编译（需要 Xcode 命令行工具）：

```bash
git clone https://github.com/Azure-Vision/agent-cleaner.git && cd agent-cleaner && ./build.sh && open 清理大师.app
```

## 能清什么

| 类别 | 自动勾选 | 说明 |
|---|---|---|
| 开发服务器 | 没人在用时 | next、vite、uvicorn 等，连同启动它的 npm / `bash -c` 一起结束 |
| 自动化浏览器 | 没程序控制时 | 无头 Chrome、Playwright、chrome-devtools-mcp 等 |
| 遗留进程 | 能确定用途的 | 父进程已退出的 MCP、构建、测试进程；脚本和命令行可能没跑完，只列出 |
| Chrome 标签页 | 空白、本地服务已停 | 重复页可能有没提交的内容，只列出；其余按网站分组 |
| 占内存的 App | 否 | 300 MB 以上；只做正常退出，不强杀 |
| AI 助手会话 | 否 | 显示闲置时间（目前只有 Claude 能查到），清理前会再确认 |

「自动勾选」只选清掉没有副作用的。以下任何一条成立就不勾，并写明原因：

- 启动不到 30 分钟，或正占用 CPU
- 有页面、程序或其他设备正连着它（只被闲置的无头浏览器连着不算）
- 启动它的终端、App 或助手会话还在
- 同一项目里还有活跃的助手会话

完全不会列出：launchd 服务（开机自启、Homebrew services）、数据库、Jupyter、App 自带的 node / python。

右键某一项可以设为「始终保留」。清理记录里有原启动命令，方便重新启动。

## 支持的助手

Claude、Codex、Gemini、Cursor、OpenCode、Copilot、Qwen、Amp、Kiro、Droid、Crush、Goose、Aider、Cline 的命令行版，以及 Antigravity、Cursor、Windsurf、VS Code 等桌面 App。

开发服务器、浏览器和 MCP 是按进程本身识别的，所以不在名单里的助手留下的也能清。名单的作用是避免误伤正在用的会话。

要加新的助手，在 [`Agents.swift`](Sources/CleanCore/Agents.swift) 的 `all` 里加一行。

## Chrome 打不开窗口？

点 Chrome 图标没反应，或者显示在运行却没有窗口，多半是某个助手用你的 Chrome 开了一个无头实例，忘了关。系统以为 Chrome 已经在运行，只会激活那个看不见的实例。清理大师检测到时会提示，点「修复 Chrome」即可。

## 隐私

全部在本机完成，不联网，不收集任何数据。读取 Chrome 标签页需要你在系统弹窗里同意，不同意也能用其他功能。

## 开发

- `swift test` 跑测试（需要 Xcode）
- `清理大师.app/Contents/MacOS/CleanMaster --scan` 在终端里只看不清
- 设置环境变量 `CLEANMASTER_SCOPE=某目录` 后只认该目录里的进程，并假装过了一小时，用来安全地测试
- `./build.sh --release` 打包发布用的 `CleanMaster.zip` 和 `CleanMaster.dmg`；签名和公证用到的环境变量见脚本开头

## 许可

[MIT](LICENSE)
