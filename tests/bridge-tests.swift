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

    func submit(_ id: String, _ command: String, timeout: Double = 15, directory: URL? = nil) throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "cmd": command, "cwd": (directory ?? root).path, "timeout": timeout
        ])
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
    static func main() throws {
        try outputAndSpawn()
        try timeoutAndPipes()
        try pauseAndResume()
        try queueAndShutdown()
        try duplicateAndRecovery()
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
        try relay.submit("held-pipe", "/bin/sleep 5 & printf early-output")
        let timed = try relay.result("timeout")
        try expect(timed.timed_out && timed.exit_code != 0, "Timeout produced a success result")
        let heldPipe = try relay.result("held-pipe")
        try expect(!heldPipe.timed_out && heldPipe.exit_code == 0 && heldPipe.stdout == "early-output",
                   "A background process caused loss of already captured stdout")
        try expect(!heldPipe.stderr.isEmpty, "Missing cleanup diagnostic for inherited pipes")
        try expect(!relay.exists("late-timeout"), "Timed-out child remained alive")
    }

    private static func pauseAndResume() throws {
        let relay = try RelayFixture()
        defer { relay.cleanup() }
        relay.watcher.start()
        try relay.submit("already-claimed", "/usr/bin/touch pause-started; /bin/sleep 0.2; printf kept-running")
        try relay.awaitFile("pause-started")
        relay.watcher.stop()
        try relay.submit("while-paused", "printf resumed")
        try expect(try relay.result("already-claimed").stdout == "kept-running", "Pause interrupted already claimed work")
        try expect(relay.exists("inbox/while-paused.request.json"), "Pause claimed a new request")
        relay.watcher.start()
        try expect(try relay.result("while-paused").stdout == "resumed", "Start did not resume the paused watcher")
    }

    private static func queueAndShutdown() throws {
        let relay = try RelayFixture(maxConcurrent: 1)
        defer { relay.cleanup() }
        relay.watcher.start()
        try relay.submit("active", "printf started; /usr/bin/touch started; /bin/sleep 20; /usr/bin/touch late-shutdown")
        try relay.awaitFile("started")
        try relay.submit("queued", "printf queued")
        Thread.sleep(forTimeInterval: 0.15)
        try expect(relay.exists("inbox/queued.request.json"), "Request ran above the concurrency limit")
        relay.watcher.stop()
        relay.watcher.shutdown()
        let stopped = try relay.result("active")
        try expect(stopped.exit_code == -1 && stopped.stdout == "started" && !stopped.stderr.isEmpty,
                   "Shutdown did not preserve a controlled interruption outcome")
        try expect(relay.exists("inbox/queued.request.json") && !relay.exists("late-shutdown"),
                   "Shutdown changed queued work or left the child running")

        let resumed = BridgeWatcher(root: relay.root, scanInterval: 0.03)
        resumed.start()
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
}
