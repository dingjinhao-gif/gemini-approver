import Foundation

@main
struct LogTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let url = root.appendingPathComponent("new/logs/app.log")
        let log = FileLog(url: url)
        try log.append("first\n")

        // 复现中继线程与审批线程同时向同一文件追加的场景。
        DispatchQueue.concurrentPerform(iterations: 1000) { index in
            try! log.append("line-\(index)\n")
        }
        try log.prepare()
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        precondition(lines.first == "first")
        precondition(lines.count == 1001)
        precondition(Set(lines.dropFirst()) == Set((0..<1000).map { "line-\($0)" }))

        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        let fileMode = try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        let directoryMode = try fm.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        precondition(fileMode == 0o600 && directoryMode == 0o700)
        let old = Date(timeIntervalSinceNow: -86400 * 4)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        log.setRetentionDays(2)
        try log.append("now\n")
        let latest = try String(contentsOf: url, encoding: .utf8)
        let remaining = try fm.contentsOfDirectory(atPath: directory.path)
        precondition(latest == "now\n" && remaining == ["app.log"])

        try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        log.setRetentionDays(0)
        try log.append("today\n")
        let kept = try fm.contentsOfDirectory(atPath: directory.path)
        precondition(kept.count == 2)
        let unrelated = directory.appendingPathComponent("app.log.archive-manual")
        try Data("unrelated".utf8).write(to: unrelated)
        try log.clear()
        let cleared = try fm.contentsOfDirectory(atPath: directory.path)
        precondition(cleared == ["app.log.archive-manual"])
        try log.prepare()

        var invalidPathFailed = false
        do {
            try FileLog(url: url.appendingPathComponent("app.log")).prepare()
        } catch {
            invalidPathFailed = true
        }
        precondition(invalidPathFailed)
        print("日志测试通过")
    }
}
