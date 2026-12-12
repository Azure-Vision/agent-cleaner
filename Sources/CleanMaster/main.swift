import CleanCore
import Foundation

// 命令行：CleanMaster --scan 只看不动
if CommandLine.arguments.contains("--scan") {
    let scan = Cleaner.scan(keep: [])
    for kind in CleanItem.Kind.allCases {
        let items = scan.items.filter { $0.kind == kind }
        guard !items.isEmpty else { continue }
        print("\n[\(kind.rawValue)]")
        for i in items {
            let age = Classifier.duration(Date().timeIntervalSince1970 - i.root.start)
            let port = i.ports.map { ":\($0)" }.joined(separator: " ")
            print("\(i.recommended ? "☑" : "☐") \(Cleaner.format(i.memory))  \(i.title) \(port)  \(i.procs.count) 个进程  已运行 \(age)  \(i.note ?? "")  | \(i.detail)  | pid \(i.procs.map { String($0.pid) }.joined(separator: ","))")
        }
    }
    print("\nChrome: pid=\(scan.chromePID.map(String.init) ?? "未运行")  被无头实例占位=\(scan.chromeBlocked)")
    exit(0)
}

CleanMasterApp.main()
