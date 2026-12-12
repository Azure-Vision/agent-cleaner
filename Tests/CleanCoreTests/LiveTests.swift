import XCTest
@testable import CleanCore

/// 只针对测试自己启动的进程。
final class LiveTests: XCTestCase {
    private func spawn(_ script: String, cwd: URL) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script]
        p.currentDirectoryURL = cwd
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    func testFindsAndStopsARealServerTreeIncludingOneThatIgnoresTerm() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cm-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try """
        import http.server, signal
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        http.server.HTTPServer(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler).serve_forever()
        """.write(to: dir.appendingPathComponent("stubborn.py"), atomically: true, encoding: .utf8)
        let shell = try spawn("/usr/bin/python3 stubborn.py; true", cwd: dir)
        defer { shell.terminate() }

        var item: CleanItem?
        for _ in 0..<50 where item == nil {
            Thread.sleep(forTimeInterval: 0.2)
            let mine = ProcessTable.snapshot(cpuSample: 0).filter { ProcessTable.workingDirectory($0.pid).hasSuffix(dir.lastPathComponent) }
            item = Classifier(procs: mine, servicePIDs: [], now: Date().addingTimeInterval(3600)).items().first { !$0.ports.isEmpty }
        }
        let found = try XCTUnwrap(item, "应当识别出正在监听端口的 python 服务")
        XCTAssertTrue(found.recommended)
        XCTAssertEqual(found.root.pid, shell.processIdentifier, "应当从启动它的 bash -c 开始清")
        XCTAssertGreaterThan(found.memory, 0)

        // 真的连上去，应当立刻变成“有人在用”；断开后恢复
        let client = try spawn("exec 3<>/dev/tcp/127.0.0.1/\(found.ports[0]); sleep 20", cwd: dir)
        Thread.sleep(forTimeInterval: 0.5)
        func recheck() -> CleanItem? {
            let all = ProcessTable.snapshot(cpuSample: 0)
            let tree = Set(found.procs.map(\.pid) + [client.processIdentifier])
            return Classifier(procs: all.filter { tree.contains($0.pid) }, servicePIDs: [], now: Date().addingTimeInterval(3600)).items().first { $0.root.pid == found.root.pid }
        }
        XCTAssertEqual(recheck()?.recommended, false)
        XCTAssertEqual(recheck()?.note, "bash 正连着它")
        Terminator.terminate(ProcessTable.basicList().filter { $0.ppid == client.processIdentifier || $0.pid == client.processIdentifier }, patience: 1)

        let r = Terminator.terminate(found.procs, patience: 1)
        XCTAssertEqual(r.survivors, [])
        XCTAssertTrue(Set(found.procs.map(\.id)).isDisjoint(with: ProcessTable.basicList().map(\.id)))
    }

    func testDoesNotKillAReusedPID() throws {
        let p = try spawn("sleep 30; true", cwd: FileManager.default.temporaryDirectory)
        defer { p.terminate() }
        let stale = Proc(pid: p.processIdentifier, ppid: 1, start: 12345)
        _ = Terminator.terminate([stale], patience: 0.3)
        XCTAssertTrue(p.isRunning, "启动时间对不上，说明 pid 已经换了主人，不能结束")
    }
}
