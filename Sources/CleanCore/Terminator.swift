import Darwin
import Foundation

public enum Terminator {
    public struct Result {
        public var killed = 0
        public var survivors: [Int32] = []
    }

    /// 先礼貌地请求退出（SIGTERM），等一会儿还不走的再强制结束（SIGKILL）。
    /// 每次发信号前都核对 pid 的启动时间，防止扫描之后 pid 被别的程序复用而误杀。
    @discardableResult
    public static func terminate(_ targets: [Proc], patience: TimeInterval = 5) -> Result {
        var pending = Set(targets.map(\.id))
        let total = pending.count

        func alive() -> Set<Proc.ID> { pending.intersection(ProcessTable.basicList().map(\.id)) }
        func wait(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while !pending.isEmpty, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
                pending = alive()
            }
        }

        pending = alive()
        // 保持“父进程在前”的顺序，免得 nodemon 之类把子进程又拉起来
        for t in targets where pending.contains(t.id) { kill(t.pid, SIGTERM) }
        wait(patience)
        for t in targets where pending.contains(t.id) { kill(t.pid, SIGKILL) }
        wait(2)
        return Result(killed: total - pending.count, survivors: pending.map(\.pid))
    }
}
