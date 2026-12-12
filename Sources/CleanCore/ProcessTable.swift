import Darwin
import Foundation

/// 一个进程的快照。pid 会被系统回收再用，所以身份由 pid + 启动时间共同确定。
public struct Proc: Hashable {
    public struct ID: Hashable {
        public let pid: Int32
        public let start: TimeInterval
        public init(pid: Int32, start: TimeInterval) { self.pid = pid; self.start = start }
    }

    /// 一条已建立的 TCP 连接的两端端口。
    public struct Link: Hashable {
        public let local: UInt16, remote: UInt16
        public init(local: UInt16, remote: UInt16) { self.local = local; self.remote = remote }
    }

    public var pid: Int32
    public var ppid: Int32
    public var uid: UInt32
    public var start: TimeInterval
    public var path: String
    public var args: [String]
    public var cwd: String
    /// 与「活动监视器」的“内存”一列同口径，包含已压缩和换出到 swap 的部分。
    public var memory: UInt64
    /// 单核百分比，100 表示占满一个核。
    public var cpu: Double
    public var ports: [UInt16]
    public var links: [Link]

    public init(pid: Int32, ppid: Int32, uid: UInt32 = getuid(), start: TimeInterval = 0, path: String = "",
                args: [String] = [], cwd: String = "", memory: UInt64 = 0, cpu: Double = 0, ports: [UInt16] = [], links: [Link] = []) {
        self.pid = pid; self.ppid = ppid; self.uid = uid; self.start = start; self.path = path
        self.args = args; self.cwd = cwd; self.memory = memory; self.cpu = cpu; self.ports = ports; self.links = links
    }

    public var id: ID { ID(pid: pid, start: start) }
    public var name: String { (path as NSString).lastPathComponent }
    public var command: String { args.isEmpty ? path : args.joined(separator: " ") }
}

public enum ProcessTable {
    /// 当前用户能看到的全部进程。两次采样之间停顿一下，用来算瞬时 CPU。
    public static func snapshot(cpuSample: TimeInterval = 0.6) -> [Proc] {
        let me = getuid()
        var procs = basicList()
        let before = Dictionary(uniqueKeysWithValues: procs.filter { $0.uid == me }.map { ($0.pid, usage($0.pid).cpuSeconds) })
        let t0 = Date()
        if cpuSample > 0 { Thread.sleep(forTimeInterval: cpuSample) }
        let elapsed = max(Date().timeIntervalSince(t0), 0.001)

        for i in procs.indices {
            let pid = procs[i].pid
            procs[i].path = executablePath(pid)
            guard procs[i].uid == me else { continue }
            let u = usage(pid)
            procs[i].memory = u.footprint
            if cpuSample > 0, let b = before[pid] { procs[i].cpu = max(0, (u.cpuSeconds - b) / elapsed * 100) }
            procs[i].args = arguments(pid)
            procs[i].cwd = workingDirectory(pid)
            (procs[i].ports, procs[i].links) = sockets(pid)
        }
        return procs
    }

    /// 只有 pid / ppid / uid / 启动时间，一次 sysctl 完成，供结束进程前复核身份。
    public static func basicList() -> [Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        for _ in 0..<5 {
            var size = 0
            guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [] }
            size += size / 8
            var buf = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
            size = buf.count * MemoryLayout<kinfo_proc>.stride
            guard sysctl(&mib, 4, &buf, &size, nil, 0) == 0 else {
                if errno == ENOMEM { continue }
                return []
            }
            return buf.prefix(size / MemoryLayout<kinfo_proc>.stride).compactMap { k in
                let isZombie = k.kp_proc.p_stat == 5
                guard k.kp_proc.p_pid > 0, !isZombie else { return nil }
                let t = k.kp_proc.p_un.__p_starttime
                return Proc(pid: k.kp_proc.p_pid, ppid: k.kp_eproc.e_ppid, uid: k.kp_eproc.e_ucred.cr_uid,
                            start: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
            }
        }
        return []
    }

    static let secondsPerTick: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom) / 1_000_000_000
    }()

    static func usage(_ pid: Int32) -> (footprint: UInt64, cpuSeconds: Double) {
        var ri = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0 else { return (0, 0) }
        return (ri.ri_phys_footprint, Double(ri.ri_user_time + ri.ri_system_time) * secondsPerTick)
    }

    static func executablePath(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
    }

    static func workingDirectory(_ pid: Int32) -> String {
        var v = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, size) == size else { return "" }
        return withUnsafePointer(to: &v.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    static func arguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        return parseProcArgs(Array(buf.prefix(size)))
    }

    /// KERN_PROCARGS2 的布局：argc(4 字节) | 可执行文件路径 | 若干 \0 | argv[0] \0 argv[1] \0 … | 环境变量。
    /// 只取 argc 个，绝不读到后面的环境变量（里面可能有密钥）。
    static func parseProcArgs(_ buf: [UInt8]) -> [String] {
        guard buf.count > 4 else { return [] }
        let argc = Int(buf[0]) | Int(buf[1]) << 8 | Int(buf[2]) << 16 | Int(buf[3]) << 24
        var i = 4
        while i < buf.count, buf[i] != 0 { i += 1 }
        while i < buf.count, buf[i] == 0 { i += 1 }
        var out: [String] = []
        while out.count < argc, i < buf.count {
            let begin = i
            while i < buf.count, buf[i] != 0 { i += 1 }
            out.append(String(decoding: buf[begin..<i], as: UTF8.self))
            i += 1
        }
        while let last = out.last, last.isEmpty { out.removeLast() }
        return out
    }

    static func sockets(_ pid: Int32) -> (listening: [UInt16], links: [Proc.Link]) {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard need > 0 else { return ([], []) }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard got > 0 else { return ([], []) }
        var ports = Set<UInt16>(), links = Set<Proc.Link>()
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &s, size) == size,
                  s.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = s.psi.soi_proto.pri_tcp
            let local = UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport).byteSwapped
            if tcp.tcpsi_state == Int32(TSI_S_LISTEN) {
                ports.insert(local)
            } else if tcp.tcpsi_state == Int32(TSI_S_ESTABLISHED) {
                links.insert(.init(local: local, remote: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_fport).byteSwapped))
            }
        }
        return (ports.sorted(), Array(links))
    }

    /// 由 launchd 托管的服务（开机自启、Homebrew services 等）。它们常驻是有意为之，杀了也会被拉起。
    public static func launchdServicePIDs() -> Set<Int32> {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["list"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parseLaunchctl(String(decoding: data, as: UTF8.self))
    }

    static func parseLaunchctl(_ text: String) -> Set<Int32> {
        Set(text.split(separator: "\n").compactMap { line -> Int32? in
            let f = line.split(separator: "\t")
            // application.* 是用户打开的普通 App，不算后台服务
            guard f.count == 3, !f[2].hasPrefix("application."), let pid = Int32(f[0]) else { return nil }
            return pid
        })
    }
}
