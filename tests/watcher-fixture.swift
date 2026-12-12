import Darwin
import Foundation

/// 使用生产版的就绪通知和进程退出监听，所有锁和测试文件都留在临时目录。
@main
struct WatcherFixture {
    static func main() throws {
        let watcher = try WatcherSession()
        defer { withExtendedLifetime(watcher) {} }
        let fm = FileManager.default
        let locks = URL(fileURLWithPath: fm.currentDirectoryPath).deletingLastPathComponent()
            .appendingPathComponent("locks")
        do {
            try ProcessLease.withLease(.approval, directory: locks) {
                guard let log = fopen("fake-pids", "a") else { exit(1) }
                fputs("\(getpid())\n", log)
                fclose(log)
                if fm.fileExists(atPath: "fail-startup") { exit(64) }
                if watcher.background { try Data().write(to: URL(fileURLWithPath: "background")) }
                try watcher.reportReady()
                for _ in 0..<600 {
                    Thread.sleep(forTimeInterval: 0.1)
                    if fm.fileExists(atPath: "revoked") { exit(EX_NOPERM) }
                    if fm.fileExists(atPath: "crash") { exit(8) }
                }
            }
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(EX_TEMPFAIL)
        }
    }
}
