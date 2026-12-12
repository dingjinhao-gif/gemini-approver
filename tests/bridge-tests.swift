import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw TestFailure(message: message) }
}

private struct ResultFile: Decodable {
    let exit_code: Int
    let stdout: String
    let stderr: String
    let timed_out: Bool
    let status: String
    let request_id: String
    let submission_id: String?
}

private func inspect(_ watcher: BridgeWatcher) async throws -> [String] {
    try await withCheckedThrowingContinuation { continuation in
        watcher.inspectQueue { continuation.resume(with: $0) }
    }
}

private func preview(_ watcher: BridgeWatcher, _ id: String) async -> Result<String, Error> {
    await withCheckedContinuation { continuation in
        watcher.inspectRequest(id) { continuation.resume(returning: $0) }
    }
}

private func clear(_ watcher: BridgeWatcher) async throws -> Int {
    try await withCheckedThrowingContinuation { continuation in
        watcher.clearHistory { continuation.resume(with: $0) }
    }
}

private final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func record(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        messages.append(message)
    }
    func contains(_ fragment: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return messages.contains { $0.contains(fragment) }
    }
}

private struct RelayFixture {
    let root: URL
    let watcher: BridgeWatcher

    init(maxConcurrent: Int = 4) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("GeminiRelayTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("inbox"), withIntermediateDirectories: true)
        watcher = BridgeWatcher(root: root, scanInterval: 0.03, maxConcurrentRequests: maxConcurrent)
    }

    func file(_ path: String) -> URL {
        root.appendingPathComponent(path)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: file(path).path)
    }

    func submit(_ id: String, _ command: String, timeout: Double = 15, directory: URL? = nil,
                token: String? = nil) throws {
        var fields: [String: Any] = [
            "cmd": command, "cwd": (directory ?? root).path, "timeout": timeout
        ]
        if let token { fields["submission_id"] = token }
        let data = try JSONSerialization.data(withJSONObject: fields)
        try data.write(to: file("inbox/" + id + ".request.json"), options: .atomic)
    }

    func awaitFile(_ path: String, timeout: TimeInterval = 8) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !exists(path) {
            if ProcessInfo.processInfo.systemUptime > deadline {
                throw TestFailure(message: "Timed out waiting for " + path)
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    func result(_ id: String, suffix: String = ".result.json") throws -> ResultFile {
        let path = "outbox/" + id + suffix
        try awaitFile(path)
        return try JSONDecoder().decode(ResultFile.self, from: Data(contentsOf: file(path)))
    }

    func cleanup() {
        watcher.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
}

@main
struct RelayTests {
    static func main() async throws {
        try await readOnlyPreview()
        try localizedOutcomes()
        if CommandLine.arguments.dropFirst().first == "--localization-only" {
            print("Relay localization tests passed")
            return
        }
        try outputAndSpawn()
        try timeoutAndPipes()
        try await pauseAndResume()
        try await queueAndShutdown()
        try duplicateAndRecovery()
        try invalidRequests()
        try selectiveInterruption()
        try await backlogAndReceipts()
        try await statesAndCancellation()
        try await retentionAndPending()
        print("File relay regression tests passed")
    }

    private static func outputAndSpawn() throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        relay.watcher.start()
        try relay.submit("basic", "printf 'out'; printf 'err' >&2; exit 7")
        let basic = try relay.result("basic")
        try expect(basic.exit_code == 7 && basic.stdout == "out" && basic.stderr == "err",
                   "Changed standard stream or shell exit behavior")

        let text = String(repeating: "中", count: 72_000) + "end"
        try Data(text.utf8).write(to: relay.file("long"))
        try Data([255] + Array("valid-after-byte".utf8)).write(to: relay.file("mixed"))
        try relay.submit("long", "/bin/cat long; /bin/cat long >&2")
        try relay.submit("mixed", "/bin/cat mixed")
        let long = try relay.result("long")
        for stream in [long.stdout, long.stderr] {
            let parts = stream.split(separator: "\n")
            try expect(parts.count == 2 && parts[0].utf8.count <= 65_536 && parts[0].hasSuffix("end"),
                       "Output tail lost its byte bound or final text")
        }
        try expect(try relay.result("mixed").stdout == "\u{fffd}valid-after-byte",
                   "Invalid UTF-8 discarded valid adjacent output")

        try Data("{".utf8).write(to: relay.file("inbox/invalid.request.json"), options: .atomic)
        try relay.submit("bad-cwd", "printf must-not-run", directory: relay.file("missing"))
        for id in ["invalid", "bad-cwd"] {
            let failure = try relay.result(id)
            try expect(failure.exit_code != 0 && failure.stdout.isEmpty && !failure.stderr.isEmpty,
                       "Did not return an explicit failure for " + id)
        }
    }

    private static func timeoutAndPipes() throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        relay.watcher.start()
        try relay.submit("timeout", "(trap '' TERM; /bin/sleep 3; /usr/bin/touch late-timeout) & wait", timeout: 0.3)
        try relay.submit("clean-exit", "trap 'exit 0' TERM; /bin/sleep 5; printf unexpected", timeout: 0.5)
        try relay.submit("held-pipe", "/bin/sleep 5 & printf early-output")
        let timed = try relay.result("timeout")
        try expect(timed.timed_out && timed.exit_code != 0, "Timeout produced a success result")
        let graceful = try relay.result("clean-exit")
        try expect(graceful.timed_out && graceful.status == "timed_out" && graceful.exit_code == 0,
                   "A zero exit code concealed a timeout")
        let heldPipe = try relay.result("held-pipe")
        try expect(!heldPipe.timed_out && heldPipe.exit_code == 0 && heldPipe.stdout == "early-output",
                   "A background process caused loss of already captured stdout")
        try expect(!heldPipe.stderr.isEmpty, "Missing cleanup diagnostic for inherited pipes")
        try expect(!relay.exists("late-timeout"), "Timed-out child remained alive")
    }

    private static func pauseAndResume() async throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        relay.watcher.start()
        try relay.submit("already-claimed", "/usr/bin/touch pause-started; /bin/sleep 0.2; printf kept-running")
        try relay.awaitFile("pause-started")
        relay.watcher.stop()
        try relay.submit("while-paused", "printf resumed")
        try expect(try relay.result("already-claimed").stdout == "kept-running", "Pause interrupted already claimed work")
        try expect(relay.exists("inbox/while-paused.request.json"), "Pause claimed a new request")
        let reviewed = try await inspect(relay.watcher)
        relay.watcher.start(approvedQueuedIDs: Set(reviewed))
        try expect(try relay.result("while-paused").stdout == "resumed", "Start did not resume the paused watcher")
    }

    private static func queueAndShutdown() async throws {
        let relay = try RelayFixture(maxConcurrent: 1)
        defer { relay.cleanup() }
        relay.watcher.start()
        try relay.submit("active", "printf started; /usr/bin/touch started; /bin/sleep 20; /usr/bin/touch late-shutdown")
        try relay.awaitFile("started")
        try relay.submit("queued", "printf queued")
        try await Task.sleep(nanoseconds: 150_000_000)
        try expect(relay.exists("inbox/queued.request.json"), "Request ran above the concurrency limit")
        relay.watcher.stop()
        relay.watcher.shutdown()
        let stopped = try relay.result("active")
        try expect(stopped.exit_code == -1 && stopped.stdout == "started" && !stopped.stderr.isEmpty,
                   "Shutdown did not preserve a controlled interruption outcome")
        try expect(relay.exists("inbox/queued.request.json") && !relay.exists("late-shutdown"),
                   "Shutdown changed queued work or left the child running")

        let resumed = BridgeWatcher(root: relay.root, scanInterval: 0.03)
        let reviewed = try await inspect(resumed)
        resumed.start(approvedQueuedIDs: Set(reviewed))
        defer { resumed.shutdown() }
        try expect(try relay.result("queued").stdout == "queued", "Fresh watcher did not resume pending work")
        try expect(try relay.result("active").exit_code == -1, "Restart replaced an existing outcome")
    }

    private static func duplicateAndRecovery() throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }

        // Make result publication unavailable while leaving the durable spool writable.
        try Data().write(to: relay.file("outbox"))
        relay.watcher.start()
        try relay.submit("same", "printf first")
        try relay.awaitFile("results-pending/same.result.json")
        try relay.submit("same", "/usr/bin/touch duplicate-ran")
        try relay.awaitFile("results-pending/same.reject.json")
        relay.watcher.shutdown()
        try FileManager.default.removeItem(at: relay.file("outbox"))

        let interrupted = relay.file("done/interrupted.request.json")
        try JSONSerialization.data(withJSONObject: ["cmd": "/usr/bin/touch interrupted-ran", "cwd": relay.root.path])
            .write(to: interrupted)
        try Data().write(to: relay.file("inflight/interrupted.request.json"))
        try Data().write(to: relay.file("done/historical.request.json"))
        let resumed = BridgeWatcher(root: relay.root, scanInterval: 0.03)
        resumed.start()
        defer { resumed.shutdown() }

        try expect(try relay.result("same").stdout == "first", "Recovered result lost the original output")
        try expect(try relay.result("same", suffix: ".reject.json").exit_code == -1 && !relay.exists("duplicate-ran"),
                   "Duplicate ID ran again or was not explicitly rejected")
        try expect(try relay.result("interrupted").exit_code == -1 && !relay.exists("interrupted-ran"),
                   "Recovery replayed an already archived command")
        try expect(!relay.exists("outbox/historical.result.json"), "Historical archive was treated as in flight")
    }

    private static func invalidRequests() throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        relay.watcher.start()
        let invalid: [[String: Any]] = [
            ["cwd": ""], ["cwd": false], ["cwd": NSNull()], ["cwd": [relay.root.path]], ["cwd": "relative"],
            ["cwd": relay.file("missing").path], ["timeout": "0.1"], ["timeout": true], ["timeout": NSNull()],
            ["timeout": 0], ["timeout": -1], ["timeout": 3601], ["submission_id": "invalid.token"],
            ["cmd": "   "], ["cmd": 3], ["cmd": "abc\0def"]
        ]
        for (index, values) in invalid.enumerated() {
            var fields: [String: Any] = ["cwd": relay.root.path,
                                       "cmd": "/usr/bin/touch '\(relay.file("should-not-run").path)'"]
            fields.merge(values) { _, new in new }
            let data = try JSONSerialization.data(withJSONObject: fields)
            try data.write(to: relay.file("inbox/bad-\(index).request.json"), options: .atomic)
        }
        for index in invalid.indices {
            let result = try relay.result("bad-\(index)")
            try expect(result.status == "invalid" && result.exit_code == -1 && !relay.exists("should-not-run"),
                       "Invalid field started a command: \(index)")
        }
        try Data(repeating: 32, count: 1_048_577).write(to: relay.file("inbox/large.request.json"), options: .atomic)
        try expect(try relay.result("large").stderr.contains("MiB"), "Request size limit missing")
        try relay.submit("bad-directory", "printf ignored", directory: relay.file("missing"), token: "invalid1")
        let invalidReceipt = try relay.result("bad-directory.invalid1", suffix: ".receipt.json")
        try expect(invalidReceipt.status == "invalid" && invalidReceipt.stderr.contains("cwd"), "Missing invalid receipt")
    }

    private static func localizedOutcomes() throws {
        #if LOCALIZATION_TESTING
        if let language = ProcessInfo.processInfo.environment["GEMINI_TEST_LANGUAGE"] {
            try expect(AppLanguage.isEnglish == (language == "en"), "Requested relay language was not loaded")
        }
        #endif
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        let capture = LogCapture()
        relay.watcher.setLogger { _, text in capture.record(text) }
        relay.watcher.start()
        let id = "核对-%@"
        try relay.submit(id, "printf '%s' '验证_%@_OK'", token: "attempt-1")
        let result = try relay.result(id + ".attempt-1", suffix: ".receipt.json")
        try expect(result.status == "success" && result.request_id == id && result.submission_id == "attempt-1"
                   && result.stdout == "验证_%@_OK", "Localization changed user data or the receipt")
        try expect(capture.contains(AppLanguage.isEnglish ? "Relay [核对-%@] Running." : "中继执行 [核对-%@]"),
                   "Missing localized execution message")
        try relay.submit("invalid-dir", "pwd", directory: relay.file("does-not-exist"))
        let invalid = try relay.result("invalid-dir")
        try expect(invalid.status == "invalid" && invalid.stderr.contains(AppLanguage.isEnglish
                   ? "cwd must be the absolute path" : "cwd应为已存在目录的绝对路径"),
                   "Missing localized request validation error")
        try relay.submit(id, "pwd", token: "attempt-2")
        let rejection = try relay.result(id + ".attempt-2", suffix: ".receipt.json")
        try expect(rejection.status == "rejected" && rejection.stderr.contains(AppLanguage.isEnglish
                   ? "duplicate request ID" : "重复提交已拒绝"), "Missing localized duplicate receipt")
    }

    private static func readOnlyPreview() async throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        let capture = LogCapture()
        relay.watcher.setLogger { _, message in capture.record(message) }
        let command = "printf private-preview\n/usr/bin/touch ran-preview"
        try relay.submit("selected", command, timeout: 12.5)
        try relay.submit("big", "printf " + String(repeating: "长", count: 4200) + "hidden-end")
        try Data("{".utf8).write(to: relay.file("inbox/invalid.request.json"))
        let file = relay.file("inbox/selected.request.json")
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        _ = try await inspect(relay.watcher)
        let body = try await preview(relay.watcher, "selected").get()
        try expect(body.contains(command) && body.contains(relay.root.path) && body.contains(AppLanguage.isEnglish ? "Timeout  12.5 s" : "超时  12.5秒"),
                   "预览没有保留命令、目录和超时")
        let longBody = try await preview(relay.watcher, "big").get()
        try expect(longBody.contains(AppLanguage.isEnglish ? "Preview truncated" : "截断") && longBody.contains("big.request.json") && !longBody.contains("hidden-end"),
                   "长预览没有明确提示查看原文件")
        let mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        try expect(mode == 0o644 && !relay.exists("ran-preview") && !relay.exists("done")
                    && !relay.exists(".watcher.lock") && !capture.contains("private-preview"),
                   "预览修改了请求、启动了任务或将正文写入日志")
        try relay.submit("selected", "printf changed")
        try relay.submit("new", "printf new")
        for id in ["selected", "new", "invalid", "../other"] {
            guard case let .failure(error) = await preview(relay.watcher, id), !error.localizedDescription.isEmpty else {
                throw TestFailure(message: "预览没有拒绝已变更、未检查或无效的请求 \(id)")
            }
        }
    }

    private static func selectiveInterruption() throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        relay.watcher.start()
        try relay.submit("cancel", "/usr/bin/touch cancel-started; /bin/sleep 10")
        try relay.submit("keep", "/usr/bin/touch keep-started; /bin/sleep 0.4; printf kept")
        try relay.awaitFile("cancel-started")
        try relay.awaitFile("keep-started")
        relay.watcher.interrupt(ids: ["cancel", "missing"])
        try relay.submit("new", "printf accepted")
        try expect(try relay.result("cancel").status == "interrupted", "选中的任务没有中断")
        try expect(try relay.result("keep").stdout == "kept", "误中断未选中的任务")
        try expect(try relay.result("new").stdout == "accepted", "中断一项任务后没有继续接收")
    }

    private static func backlogAndReceipts() async throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        let capture = LogCapture()
        relay.watcher.setLogger { _, text in capture.record(text) }
        try relay.submit("old", "printf hidden-token", token: "A")
        try relay.submit("skip", "/usr/bin/touch skipped-task")
        try relay.submit("changed", "printf original")
        let before = try await inspect(relay.watcher)
        try expect(before == ["changed", "old", "skip"] && !relay.exists("outbox") && !relay.exists("done"),
                   "Inspecting the inbox changed the filesystem")
        try relay.submit("changed", "/usr/bin/touch modified-task")
        try relay.submit("unreviewed", "/usr/bin/touch late-task")
        relay.watcher.start(approvedQueuedIDs: ["old", "changed"])
        let original = try relay.result("old.A", suffix: ".receipt.json")
        try expect(original.stdout == "hidden-token" && original.request_id == "old" && original.status == "success",
                   "Explicitly approved request or its receipt was lost")
        for id in ["skip", "changed", "unreviewed"] {
            try expect(try relay.result(id).status == "skipped", "Unreviewed backlog was not skipped: \(id)")
        }
        try expect(!relay.exists("skipped-task") && !relay.exists("modified-task") && !relay.exists("late-task"),
                   "Ran an unapproved command")
        try relay.submit("old", "printf second", token: "B")
        let second = try relay.result("old.B", suffix: ".receipt.json")
        try expect(second.status == "rejected" && second.submission_id == "B", "No independent duplicate outcome")
        try expect(try relay.result("old").stdout == "hidden-token", "Duplicate replaced original")
        try expect(!capture.contains("hidden-token"), "Command or its output leaked into the activity log")
        for (name, mode) in [("inbox", 0o700), ("outbox", 0o700), ("done", 0o700),
                             ("done/old.request.json", 0o600), ("outbox/old.result.json", 0o600)] {
            let attrs = try FileManager.default.attributesOfItem(atPath: relay.file(name).path)
            try expect(attrs[.posixPermissions] as? Int == mode, "Insufficient privacy for \(name)")
        }
        let cleared = try await clear(relay.watcher)
        try expect(cleared > 0 && !relay.exists("done/old.request.json") && !relay.exists("outbox/old.A.receipt.json"),
                   "History was not cleared")
        try relay.submit("old", "/usr/bin/touch replay", token: "C")
        let afterCleanup = try relay.result("old.C", suffix: ".receipt.json")
        try expect(afterCleanup.status == "rejected" && !relay.exists("replay"), "History deletion allowed replay")
    }

    @MainActor
    private static func statesAndCancellation() async throws {
        let relay = try RelayFixture(maxConcurrent: 1)
        let second = BridgeWatcher(root: relay.root, scanInterval: 0.03)
        defer { second.shutdown(); relay.cleanup() }
        var state = BridgeWatcher.State()
        var competitor = BridgeWatcher.State()
        relay.watcher.setStateHandler { state = $0 }
        second.setStateHandler { competitor = $0 }
        func until(_ description: String, _ ready: () -> Bool) async throws {
            for _ in 0..<500 {
                if ready() { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            throw TestFailure(message: "No expected state: " + description)
        }
        relay.watcher.start()
        try await until("listening") { state.phase == .listening }
        second.start()
        try await until("waiting for lock") { competitor.phase == .waitingForLock }
        try relay.submit("current", "/usr/bin/touch currently-running; /bin/sleep 10")
        try relay.awaitFile("currently-running")
        try relay.submit("waiting", "printf wait")
        try await until("live ids") { state.runningIDs == ["current"] && state.queuedIDs == ["waiting"] }
        relay.watcher.stop()
        try await until("draining") { state.phase == .draining && !state.enabled }
        let cleared = try await clear(relay.watcher)
        try expect(cleared == 0 && relay.exists("done/current.request.json"), "Cleared active request")
        relay.watcher.interruptAll()
        try await until("handed off lock") { competitor.phase == .listening && state.phase == .off }
        try expect(try relay.result("current").status == "interrupted", "Stop then interrupt did not work")
        try relay.submit("finish", "/usr/bin/touch finishing; /bin/sleep 0.2; printf done")
        try relay.awaitFile("finishing")
        await withCheckedContinuation { continuation in
            second.shutdownAsync(interrupt: false) { continuation.resume() }
        }
        try expect(try relay.result("finish").stdout == "done", "Graceful shutdown dropped an active command")
    }

    private static func retentionAndPending() async throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        let fm = FileManager.default
        try fm.createDirectory(at: relay.file("done"), withIntermediateDirectories: true)
        let historical = relay.file("done/historical.request.json")
        try Data("old".utf8).write(to: historical)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400 * 4)], ofItemAtPath: historical.path)
        try Data().write(to: relay.file("outbox"))
        relay.watcher.setRetentionDays(1)
        relay.watcher.start()
        try relay.submit("active", "printf retained", token: "first")
        try relay.awaitFile("results-pending/active.result.json")
        try expect(!relay.exists("done/historical.request.json") && relay.exists("used/historical.request.json"),
                   "Retention failed to protect identifiers")
        _ = try await clear(relay.watcher)
        try expect(relay.exists("done/active.request.json") && relay.exists("results-pending/active.result.json"),
                   "Pending history was lost")
        try fm.removeItem(at: relay.file("outbox"))
        let receipt = try relay.result("active.first", suffix: ".receipt.json")
        try expect(receipt.stdout == "retained", "A failed publication lost its receipt")
    }
}
