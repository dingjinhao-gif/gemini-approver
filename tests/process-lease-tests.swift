import Darwin
import Foundation

@main
struct ProcessLeaseTests {
    static func main() throws {
        if CommandLine.arguments.count == 2 {
            let directory = URL(fileURLWithPath: CommandLine.arguments[1])
            try ProcessLease.withLease(.approval, directory: directory) {
                try Data().write(to: directory.appendingPathComponent("ready"))
                sleep(20)
            }
            return
        }

        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("approver-locks-" + UUID().uuidString)
        defer { try? fm.removeItem(at: directory) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [directory.path]
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        for _ in 0..<200 {
            if fm.fileExists(atPath: directory.appendingPathComponent("ready").path) { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        try expectBusy(.approval, directory)
        try ProcessLease.withLease(.desktop, directory: directory) {
            try expectBusy(.desktop, directory)
        }
        kill(child.processIdentifier, SIGKILL)
        child.waitUntilExit()
        try ProcessLease.withLease(.approval, directory: directory) {}
        try ProcessLease.withLease(.desktop, directory: directory) {}
        print("审批进程互斥、桌面操作互斥及异常退出释放测试通过")
    }

    static func expectBusy(_ resource: ProcessLease.Resource, _ directory: URL) throws {
        do {
            _ = try ProcessLease.acquire(resource, directory: directory)
            preconditionFailure("重复获取同一把锁应当失败")
        } catch ProcessLease.LeaseError.busy(let blocked) {
            precondition(blocked == resource)
        }
    }
}
