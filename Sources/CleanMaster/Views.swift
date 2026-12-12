import CleanCore
import SwiftUI

struct CleanMasterApp: App {
    @State private var model = Model()

    var body: some Scene {
        Window("清理大师", id: "main") {
            MainView(model: model)
        }
        .defaultSize(width: 720, height: 680)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("重新扫描") { Task { await model.refresh() } }.keyboardShortcut("r")
                Button("查看清理记录") { model.openLog() }
            }
        }

        MenuBarExtra {
            MenuPanel(model: model)
        } label: {
            // 堆到 1 GB 以上才显示数字，平时只有图标
            if model.recommendedMemory > 1_073_741_824 {
                Label(Cleaner.format(model.recommendedMemory), systemImage: "wind").labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "wind")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: 主窗口

struct MainView: View {
    @Bindable var model: Model
    @State private var confirming = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 0) {
            header.padding(20)
            Divider()
            list
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 10)
        }
        .frame(minWidth: 600, minHeight: 460)
        .task { await model.refresh() }
        .onChange(of: phase) { _, now in if now == .active { Task { await model.refreshIfStale() } } }
        .confirmationDialog("要结束 \(chosenSessions.count) 个 AI 助手会话的进程吗？", isPresented: $confirming) {
            Button("结束并清理", role: .destructive) { Task { await model.cleanChosen() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(chosenSessions.map(\.title).prefix(6).joined(separator: "\n") + "\n\n正在执行的任务会中断。只结束进程，不删除任何对话记录。")
        }
    }

    private var chosenSessions: [CleanItem] { model.chosenItems.filter { $0.kind == .session } }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.scan == nil ? "—" : Cleaner.format(model.chosenMemory))
                    .font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                Text(summary).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button { Task { await model.autoSelect() } } label: {
                Text("自动勾选").font(.title3).frame(width: 90, height: 34)
            }
            .disabled(model.busy != nil)
            .help("只勾选清理后没有副作用的：没有页面、程序、终端或 AI 助手会话还在用。")
            Button {
                if chosenSessions.isEmpty { Task { await model.cleanChosen() } } else { confirming = true }
            } label: {
                Text(model.busy ?? "一键清理").font(.title3.weight(.semibold)).frame(width: 130, height: 34)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.busy != nil || model.chosenCount == 0)
        }
    }

    private var summary: String {
        if let m = model.message { return m }
        if model.scan == nil { return "正在查看有哪些进程…" }
        if model.chosenCount == 0 { return model.items.isEmpty && model.tabs.isEmpty ? "很干净，没有需要清理的" : "没有建议清理的，可以在下面手动勾选" }
        return "已勾选 " + Model.count(model.chosenItems, model.chosenTabs)
    }

    private var list: some View {
        List {
            if model.scan?.chromeBlocked == true { ChromeBanner(model: model) }
            section(.devServer, "开发服务器", "AI 助手或终端启动的 next、vite 等服务。需要时重新启动即可。")
            section(.browser, "自动化浏览器", "测试用的 Chrome。忘了关会占内存，还会让你自己的 Chrome 打不开窗口。")
            section(.leftover, "遗留进程", "启动它们的程序已经退出，没人管了。")
            TabSections(model: model)
            section(.app, "占内存的 App", "默认不清理。勾选后会正常退出，有没保存的内容时 App 会先问你。")
            section(.session, "AI 助手会话", "Claude、Codex、Gemini 等。默认不清理，闲置几天的可以手动勾选。")
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private func section(_ kind: CleanItem.Kind, _ title: String, _ hint: String) -> some View {
        let items = model.items(kind)
        if !items.isEmpty {
            Section {
                ForEach(items) { ItemRow(model: model, item: $0) }
            } header: { SectionHeader(title: "\(title)（\(items.count)）", hint: hint) }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if model.swap.total > 0 {
                Text("交换区已用 \(Cleaner.format(model.swap.used)) / \(Cleaner.format(model.swap.total))")
                    .foregroundStyle(model.swap.used * 10 > model.swap.total * 9 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .help("内存不够时系统会把数据换到磁盘。数值大说明电脑在硬撑，会变卡。")
            }
            Spacer()
            if !model.lastClosedURLs.isEmpty {
                Button("恢复刚关闭的 \(model.lastClosedURLs.count) 个标签页") { model.reopenTabs() }
            }
            Button("清理记录") { model.openLog() }
            Button("重新扫描") { Task { await model.refresh() } }.disabled(model.busy != nil)
        }
        .buttonStyle(.link).font(.callout)
    }
}

struct SectionHeader: View {
    let title: String, hint: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.headline).foregroundStyle(.primary)
            Text(hint).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct ChromeBanner: View {
    let model: Model
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("你的 Chrome 现在打不开窗口").font(.headline)
                Text("一个没有界面的测试用 Chrome 占住了位置，点图标只会激活它。").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("修复 Chrome") { Task { await model.repairChrome() } }.disabled(model.busy != nil)
        }
        .padding(.vertical, 8)
    }
}

struct ItemRow: View {
    let model: Model
    let item: CleanItem

    var body: some View {
        Toggle(isOn: Binding(get: { model.isOn(item) }, set: { model.set(item, $0) })) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.title).lineLimit(1)
                        if item.kind != .session, item.kind != .app, let port = item.ports.first {
                            Text(verbatim: ":\(port)").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if item.kind != .session, let note = item.note {
                        Text(note).font(.callout).foregroundStyle(item.recommended ? .green : .orange)
                    }
                }
                Spacer()
                Text(Cleaner.format(item.memory)).monospacedDigit()
                    .fontWeight(item.memory > 1_073_741_824 ? .semibold : .regular)
            }
            .padding(.leading, 4)
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 3)
        .help(item.root.command)
        .contextMenu {
            if item.kind != .app && item.kind != .session {
            Button(model.isKept(item) ? "取消始终保留" : "始终保留，不再清理") { Task { await model.toggleKeep(item) } }
            Button("拷贝启动命令") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("cd '\(item.root.cwd)' && \(item.root.command)", forType: .string)
            }
            if !item.root.cwd.isEmpty {
                Button("在访达中显示目录") { NSWorkspace.shared.open(URL(fileURLWithPath: item.root.cwd)) }
            }
            }
        }
    }

    private var subtitle: String {
        let age = "已运行 \(Classifier.duration(Date().timeIntervalSince1970 - item.root.start))"
        if item.kind == .session {
            return [item.note ?? "", item.detail, "\(item.procs.count) 个进程"].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return [age, "\(item.procs.count) 个进程", item.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// MARK: 标签页

struct TabSections: View {
    let model: Model

    private var suggested: [TabSuggestion] { model.tabs.filter { $0.reason != nil } }
    private var byDomain: [(domain: String, tabs: [TabSuggestion])] {
        Dictionary(grouping: model.tabs.filter { $0.reason == nil }) { URL(string: $0.tab.url)?.host() ?? "其他" }
            .map { ($0.key, $0.value) }
            .sorted { ($0.tabs.count, $1.domain) > ($1.tabs.count, $0.domain) }
    }

    var body: some View {
        if let e = model.tabError {
            Section {
                HStack {
                    Text(e).foregroundStyle(.secondary)
                    Spacer()
                    if model.tabsNeedConsent { Button("允许读取标签页") { Task { await model.allowTabs() } } }
                }
            } header: { SectionHeader(title: "Chrome 标签页", hint: "关掉空白页、重复页和已停掉的本地页面。") }
        } else if !model.tabs.isEmpty {
            Section {
                ForEach(suggested) { TabRow(model: model, item: $0) }
                ForEach(byDomain, id: \.domain) { group in
                    DisclosureGroup {
                        ForEach(group.tabs) { TabRow(model: model, item: $0) }
                    } label: {
                        Toggle(isOn: Binding(get: { group.tabs.allSatisfy(model.isOn) }, set: { model.set(group.tabs, $0) })) {
                            HStack { Text(group.domain); Spacer(); Text("\(group.tabs.count) 个").foregroundStyle(.secondary) }
                                .padding(.leading, 4)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            } header: {
                SectionHeader(title: "Chrome 标签页（\(model.tabs.count)）",
                              hint: "自动勾选空白页和已停掉的本地页面。重复页可能有没提交的内容，需要手动勾。其余按网站分组。")
            }
        }
    }
}

struct TabRow: View {
    let model: Model
    let item: TabSuggestion
    var body: some View {
        Toggle(isOn: Binding(get: { model.isOn(item) }, set: { model.set([item], $0) })) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.tab.title.isEmpty ? item.tab.url : item.tab.title).lineLimit(1)
                    Text(item.tab.url).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if let note = item.reason ?? (item.tab.active ? "正在看" : nil) {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 4)
        }
        .toggleStyle(.checkbox)
    }
}

// MARK: 菜单栏

struct MenuPanel: View {
    let model: Model
    @Environment(\.openWindow) private var openWindow

    private var caption: String {
        let what = Model.count(model.recommended, model.tabs.filter(\.safe))
        return what.isEmpty ? "很干净，没有需要清理的" : "可放心清理 " + what
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Cleaner.format(model.recommendedMemory)).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(model.message ?? caption)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.recommended.prefix(5)) { i in
                HStack { Text(i.title).lineLimit(1); Spacer(); Text(Cleaner.format(i.memory)).monospacedDigit().foregroundStyle(.secondary) }
                    .font(.callout)
            }
            Button { Task { await model.cleanRecommended() } } label: {
                Text(model.busy ?? "一键清理").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy != nil)
            if model.scan?.chromeBlocked == true {
                Button { Task { await model.repairChrome() } } label: { Text("Chrome 打不开？点这里修复").frame(maxWidth: .infinity) }
                    .controlSize(.large).disabled(model.busy != nil)
            }
            Divider()
            HStack {
                Button("打开主窗口") { openWindow(id: "main"); NSApp.activate() }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }
            .buttonStyle(.link)
        }
        .padding(16).frame(width: 300)
        .task { await model.refreshIfStale() }
    }
}
