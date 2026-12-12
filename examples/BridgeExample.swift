import Darwin
import Foundation

// 用真实的BridgeWatcher核对一次只读请求。所有路径都在这次运行专用的临时目录中。
private struct Receipt: Codable {
    let request_id: String
    let submission_id: String
    let status: String
    let exit_code: Int
    let stdout: String
    let stderr: String
    let timed_out: Bool
    let duration_sec: Double
}

private struct ExampleError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main
private struct RelayExample {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("GeminiRelayExample-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let work = root.appendingPathComponent("working directory")
        try fm.createDirectory(at: work, withIntermediateDirectories: false)
        // pwd返回物理路径。在macOS上，/var和/tmp可能指向/private下的目录。
        guard let path = realpath(work.path, nil) else { throw ExampleError("Could not resolve the working directory.") }
        defer { free(path) }
        let directory = String(cString: path)

        // 示例只演示pwd。不从终端参数或示例文件执行任意命令。
        let fixture = try Data(contentsOf: URL(fileURLWithPath: "examples/pwd.request.json"))
        guard let sample = try JSONSerialization.jsonObject(with: fixture) as? [String: Any],
              sample["cmd"] as? String == "pwd", sample["cwd"] as? String == "/tmp",
              sample["timeout"] as? Int == 30, let sampleToken = sample["submission_id"] as? String,
              UUID(uuidString: sampleToken) != nil else {
            throw ExampleError("Invalid pwd.request.json example.")
        }
        let example = try JSONDecoder().decode(Receipt.self, from: Data(
            contentsOf: URL(fileURLWithPath: "examples/pwd.receipt.json")))
        guard example.submission_id == sampleToken, example.status == "success",
              example.exit_code == 0, !example.timed_out, example.stdout == "/private/tmp\n" else {
            throw ExampleError("The sample receipt does not match the sample request.")
        }

        let watcher = BridgeWatcher(root: root, scanInterval: 0.05, maxConcurrentRequests: 1)
        defer { watcher.shutdown() }
        watcher.start()
        let inbox = root.appendingPathComponent("inbox")
        try waitFor(inbox)

        let id = UUID().uuidString
        let token = UUID().uuidString
        let request = try JSONSerialization.data(withJSONObject: [
            "cmd": "pwd", "cwd": directory, "timeout": 30, "submission_id": token
        ], options: [.sortedKeys, .withoutEscapingSlashes])
        let temp = inbox.appendingPathComponent(id + ".tmp")
        let name = id + ".request.json"
        try request.write(to: temp, options: .withoutOverwriting)
        try fm.moveItem(at: temp, to: inbox.appendingPathComponent(name))
        print(name, String(decoding: request, as: UTF8.self), separator: "\n")

        let receiptName = id + "." + token + ".receipt.json"
        let receipt = root.appendingPathComponent("outbox").appendingPathComponent(receiptName)
        try waitFor(receipt)
        let bytes = try Data(contentsOf: receipt)
        let result = try JSONDecoder().decode(Receipt.self, from: bytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let readable = try encoder.encode(result)
        print(receiptName, String(decoding: readable, as: UTF8.self), separator: "\n")
        guard result.request_id == id, result.submission_id == token,
              result.status == "success", result.exit_code == 0, !result.timed_out,
              result.stdout == directory + "\n", result.stderr.isEmpty, result.duration_sec >= 0,
              fm.fileExists(atPath: root.appendingPathComponent("done").appendingPathComponent(name).path) else {
            throw ExampleError("The relay receipt did not match this pwd request.")
        }
        print("Verified pwd in a temporary directory.")
    }

    private static func waitFor(_ url: URL) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !FileManager.default.fileExists(atPath: url.path) {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                throw ExampleError("Timed out waiting for \(url.lastPathComponent).")
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
}
