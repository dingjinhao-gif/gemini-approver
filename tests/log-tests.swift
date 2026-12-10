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
