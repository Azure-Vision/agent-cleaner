import Foundation

/// 从 Claude 桌面端的会话记录里读标题和最后活动时间；读不到时退回到对话文件的修改时间。
/// 这些文件的格式没有公开承诺，所以任何一步失败都只是少显示一点信息。
public enum SessionStore {
    private struct Record: Decodable {
        let cliSessionId: String?
        let title: String?
        let lastActivityAt: Double?
    }

    public static func load(ids: Set<String>, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String: SessionInfo] {
        guard !ids.isEmpty else { return [:] }
        let fm = FileManager.default
        var out: [String: SessionInfo] = [:]

        let desktop = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        if let files = fm.enumerator(at: desktop, includingPropertiesForKeys: nil) {
            for case let f as URL in files where f.lastPathComponent.hasPrefix("local_") && f.pathExtension == "json" {
                guard let data = try? Data(contentsOf: f), let r = try? JSONDecoder().decode(Record.self, from: data),
                      let id = r.cliSessionId, ids.contains(id) else { continue }
                out[id] = SessionInfo(title: r.title, lastActivity: r.lastActivityAt.map { Date(timeIntervalSince1970: $0 / 1000) })
            }
        }

        let projects = home.appendingPathComponent(".claude/projects")
        for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
            for id in ids {
                let file = dir.appendingPathComponent(id + ".jsonl")
                guard let m = try? fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date else { continue }
                var info = out[id] ?? SessionInfo()
                info.lastActivity = max(info.lastActivity ?? .distantPast, m)
                out[id] = info
            }
        }
        return out
    }
}
