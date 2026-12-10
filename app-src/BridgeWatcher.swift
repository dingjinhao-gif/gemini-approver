import Darwin
import Foundation

/// Owns request claims and result delivery on a serial queue.
final class BridgeWatcher: @unchecked Sendable {
    enum LogKind { case info, warning }

    private static let requestSuffix = ".request.json"
    private static let resultSuffix = ".result.json"
    private let root: URL
    private let scanInterval: TimeInterval
    private let maxConcurrentRequests: Int
    private let queue = DispatchQueue(label: "GeminiApprover.relay")
    private let workers = DispatchQueue(label: "GeminiApprover.relay.workers", attributes: .concurrent)
    private let runningJobs = DispatchGroup()
    private let fm = FileManager.default
    private var timer: DispatchSourceTimer?
    private var enabled = false
    private var shuttingDown = false
    private var lockFD: Int32 = -1
    private var active: [String: RelayJob] = [:]
    private var pendingInMemory: [String: Data] = [:]
    private var reportedFailures: Set<String> = []
    private var log: (LogKind, String) -> Void = { _, _ in }

    private var inbox: URL { root.appendingPathComponent("inbox") }
    private var outbox: URL { root.appendingPathComponent("outbox") }
    private var archive: URL { root.appendingPathComponent("done") }
    private var rejected: URL { archive.appendingPathComponent("rejected") }
    private var inFlight: URL { root.appendingPathComponent("inflight") }
    private var pending: URL { root.appendingPathComponent("results-pending") }

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("gemini-bridge"),
         scanInterval: TimeInterval = 1.5, maxConcurrentRequests: Int = 4) {
        self.root = root
        self.scanInterval = scanInterval
        self.maxConcurrentRequests = max(1, maxConcurrentRequests)
    }

    deinit {
        timer?.cancel()
        if lockFD >= 0 { close(lockFD) }
    }

    func setLogger(_ logger: @escaping (LogKind, String) -> Void) {
        queue.sync { log = logger }
    }

    func start() {
        queue.sync {
            guard !shuttingDown else { return }
            enabled = true
            if timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(), repeating: scanInterval, leeway: .milliseconds(50))
                timer.setEventHandler { [weak self] in self?.tick() }
                self.timer = timer
                timer.resume()
            }
        }
    }

    /// Stop claiming requests and let active jobs finish.
    func stop() {
        queue.sync { enabled = false }
    }

    /// Cancel active jobs and let workers persist their results before the application exits.
    func shutdown() {
        queue.sync {
            enabled = false
            shuttingDown = true
            timer?.cancel()
            timer = nil
            for job in active.values { job.cancel() }
        }

        if runningJobs.wait(timeout: .now() + 5) == .success {
            queue.sync {
                if lockFD >= 0 {
                    deliverResults()
                    close(lockFD)
                    lockFD = -1
                }
            }
        } else {
            queue.async {
                self.log(.warning, "中继退出时仍有请求未完成，会在下次启动核对中断状态。")
            }
        }
    }

    private func tick() {
        if lockFD < 0 {
            guard enabled else { return }
            do {
                guard try openRelay() else {
                    warnOnce("startup", "另一实例正在使用命令中继，等待其退出")
                    return
                }
                reportedFailures.remove("startup")
                log(.info, "命令中继已启动，监听 " + inbox.path)
                recoverInterruptedRequests()
            } catch {
                warnOnce("startup", "无法启动命令中继：\(error.localizedDescription)")
                return
            }
        }

        deliverResults()
        guard enabled && active.count < maxConcurrentRequests else { return }
        do {
            let files = try fm.contentsOfDirectory(atPath: inbox.path)
            reportedFailures.remove("scan")
            for file in files.sorted() where file.hasSuffix(Self.requestSuffix) {
                guard active.count < maxConcurrentRequests, pendingInMemory.count < maxConcurrentRequests else { break }
                claim(file)
            }
        } catch {
            warnOnce("scan", "无法读取中继收件箱：\(error.localizedDescription)")
        }
    }

    private func openRelay() throws -> Bool {
        for directory in [inbox, archive, rejected, inFlight, pending] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let lockPath = root.appendingPathComponent(".watcher.lock").path
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw RelaySystemError("打开中继锁", errno) }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK { return false }
            throw RelaySystemError("锁定中继目录", code)
        }
        lockFD = descriptor
        return true
    }

    private func recoverInterruptedRequests() {
        do {
            for file in try fm.contentsOfDirectory(atPath: inFlight.path) where file.hasSuffix(Self.requestSuffix) {
                let base = String(file.dropLast(Self.requestSuffix.count))
                let result = base + Self.resultSuffix
                if !exists(file, in: archive) || isRegularFile(result, in: outbox) || isRegularFile(result, in: pending) {
                    clearMarker(for: result)
                } else {
                    let reason = "中继在请求完成前退出或结果缺失，命令可能已执行。请核对实际状态，再决定是否用新请求名重试。"
                    log(.warning, "中继 [\(base)] 缺少结果，已标记为中断")
                    stage(RelayResult.failure(reason), as: result)
                }
            }
        } catch {
            warnOnce("recover", "无法核对已归档的中继请求：\(error.localizedDescription)")
        }
    }

    private func claim(_ file: String) {
        let base = String(file.dropLast(Self.requestSuffix.count))
        let source = inbox.appendingPathComponent(file)
        let destination = archive.appendingPathComponent(file)
        let result = base + Self.resultSuffix
        let duplicate = active[base] != nil || fm.fileExists(atPath: destination.path)
            || isRegularFile(result, in: outbox) || isRegularFile(result, in: pending) || pendingInMemory[result] != nil

        do {
            if duplicate {
                let rejectedFile = rejected.appendingPathComponent(UUID().uuidString + Self.requestSuffix)
                try fm.moveItem(at: source, to: rejectedFile)
                let reason = "请求名已使用，重复提交已拒绝。请使用新的请求名。"
                stage(RelayResult.failure(reason), as: base + ".reject.json")
                log(.warning, "中继 [\(base)] \(reason)")
            } else {
                // Write intent first. Recovery only reports interrupted work if the claim was archived.
                try Data().write(to: inFlight.appendingPathComponent(file), options: .atomic)
                do {
                    try fm.moveItem(at: source, to: destination)
                } catch {
                    clearMarker(for: result)
                    throw error
                }
                execute(destination, base: base)
            }
            reportedFailures.remove("claim:" + file)
        } catch {
            // The producer may have withdrawn the request after directory enumeration.
            if fm.fileExists(atPath: source.path) {
                warnOnce("claim:" + file, "中继 [\(base)] 无法归档请求：\(error.localizedDescription)")
            }
        }
    }

    private func execute(_ file: URL, base: String) {
        do {
            guard isRegularFile(file.lastPathComponent, in: archive) else {
                throw RelaySystemError("读取中继请求文件", EINVAL)
            }
            let request = try RelayRequest(file: file)
            let job = RelayJob(request)
            active[base] = job
            let preview = request.command.prefix(60)
            log(.info, "中继执行 [\(base)] \(preview)\(preview.endIndex == request.command.endIndex ? "" : "…")")
            runningJobs.enter()
            workers.async {
                let result = job.run()
                self.queue.async {
                    self.active.removeValue(forKey: base)
                    let name = base + Self.resultSuffix
                    self.stage(result, as: name)
                    self.deliverResults()
                    let status = result.timedOut ? "超时" : "exit=\(result.exitCode)"
                    if self.isRegularFile(name, in: self.outbox) {
                        self.log(.info, "中继完成 [\(base)] \(status)")
                    } else {
                        self.log(.warning, "中继 [\(base)] 已结束（\(status)），结果待写入")
                    }
                    self.runningJobs.leave()
                }
            }
        } catch {
            log(.warning, "中继请求 [\(base)] 无效：\(error.localizedDescription)")
            stage(RelayResult.failure(error.localizedDescription), as: base + Self.resultSuffix)
        }
    }

    private func exists(_ file: String, in directory: URL) -> Bool {
        fm.fileExists(atPath: directory.appendingPathComponent(file).path)
    }

    private func isRegularFile(_ file: String, in directory: URL) -> Bool {
        let attributes = try? fm.attributesOfItem(atPath: directory.appendingPathComponent(file).path)
        return attributes?[.type] as? FileAttributeType == .typeRegular
    }

    @discardableResult
    private func clearMarker(for result: String) -> Bool {
        guard result.hasSuffix(Self.resultSuffix) else { return true }
        let base = String(result.dropLast(Self.resultSuffix.count))
        let file = base + Self.requestSuffix
        do {
            if exists(file, in: inFlight) {
                try fm.removeItem(at: inFlight.appendingPathComponent(file))
            }
            reportedFailures.remove("marker:" + result)
            return true
        } catch {
            warnOnce("marker:" + result, "中继暂时无法清除请求记录 \(file)：\(error.localizedDescription)")
            return false
        }
    }

    private func stage(_ result: RelayResult, as file: String) {
        do {
            pendingInMemory[file] = try JSONEncoder().encode(result)
        } catch {
            log(.warning, "中继无法编码结果 \(file)：\(error.localizedDescription)")
        }
    }

    private func deliverResults() {
        // Keep a copy outside outbox so temporary delivery failures can survive a restart.
        for (file, data) in pendingInMemory {
            do {
                try data.write(to: pending.appendingPathComponent(file), options: .atomic)
                pendingInMemory.removeValue(forKey: file)
                reportedFailures.remove("stage:" + file)
            } catch {
                warnOnce("stage:" + file, "中继暂存结果失败 \(file)：\(error.localizedDescription)")
            }
        }
        do {
            try fm.createDirectory(at: outbox, withIntermediateDirectories: true)
            reportedFailures.remove("outbox")
        } catch {
            warnOnce("outbox", "中继无法写入结果目录，会重试：\(error.localizedDescription)")
            return
        }
        do {
            let files = try fm.contentsOfDirectory(atPath: pending.path)
            reportedFailures.remove("pending")
            for file in files where file.hasSuffix(Self.resultSuffix) || file.hasSuffix(".reject.json") {
                let staged = pending.appendingPathComponent(file)
                do {
                    try publish(Data(contentsOf: staged), as: file)
                    if clearMarker(for: file) { try fm.removeItem(at: staged) }
                } catch {
                    warnOnce("publish:" + file, "中继写入结果失败 \(file)，会重试：\(error.localizedDescription)")
                }
            }
        } catch {
            warnOnce("pending", "中继无法读取待写入结果，会重试：\(error.localizedDescription)")
        }

        // If spooling fails but outbox is writable, deliver the in-memory copy.
        for (file, data) in pendingInMemory {
            do {
                try publish(data, as: file)
                if clearMarker(for: file) { pendingInMemory.removeValue(forKey: file) }
                reportedFailures.remove("stage:" + file)
            } catch {
                warnOnce("publish:" + file, "中继写入结果失败 \(file)，会重试：\(error.localizedDescription)")
            }
        }
    }

    private func publish(_ data: Data, as file: String) throws {
        if !isRegularFile(file, in: outbox) {
            try data.write(to: outbox.appendingPathComponent(file), options: .atomic)
        }
        reportedFailures.remove("publish:" + file)
    }

    private func warnOnce(_ key: String, _ message: String) {
        if reportedFailures.insert(key).inserted { log(.warning, message) }
    }
}

private struct RelaySystemError: LocalizedError {
    let operation: String
    let code: Int32

    init(_ operation: String, _ code: Int32) {
        self.operation = operation
        self.code = code
    }

    var errorDescription: String? {
        "\(operation)失败：\(String(cString: strerror(code)))（\(code)）"
    }
}

private struct RelayRequest {
    let command: String
    let directory: String
    let timeout: Double

    init(file: URL) throws {
        let data = try Data(contentsOf: file)
        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = fields["cmd"] as? String, !command.isEmpty, !command.utf8.contains(0) else {
            throw RelaySystemError("读取中继请求的 cmd", EINVAL)
        }
        self.command = command
        let path = fields["cwd"] as? String ?? ""
        guard !path.utf8.contains(0) else { throw RelaySystemError("读取中继请求的 cwd", EINVAL) }
        directory = path.isEmpty ? NSHomeDirectory() : path
        let requestedTimeout = fields["timeout"] as? Double ?? 300
        timeout = requestedTimeout.isFinite && requestedTimeout > 0 ? min(requestedTimeout, 3600) : 300
    }
}

private struct RelayResult: Encodable {
    let exitCode: Int
    let stdout: String
    let stderr: String
    let duration: Double
    let timedOut: Bool

    enum CodingKeys: String, CodingKey {
        case exitCode = "exit_code"
        case stdout, stderr
        case duration = "duration_sec"
        case timedOut = "timed_out"
    }

    static func failure(_ message: String) -> RelayResult {
        RelayResult(exitCode: -1, stdout: "", stderr: message, duration: 0, timedOut: false)
    }
}

/// Cancellation is the only worker state shared with the scheduler.
private final class RelayJob: @unchecked Sendable {
    private let request: RelayRequest
    private let lock = NSLock()
    private var cancelled = false

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    init(_ request: RelayRequest) {
        self.request = request
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func run() -> RelayResult {
        if isCancelled { return .failure("中继退出，请求未启动。") }
        do {
            let output = try RelayPipe()
            let errors = try RelayPipe()
            let started = DispatchTime.now().uptimeNanoseconds
            let pid = try spawn(output: output, errors: errors)
            output.closeWriter()
            errors.closeWriter()
            return collect(pid: pid, output: output, errors: errors, started: started)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func spawn(output: RelayPipe, errors: RelayPipe) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes), "初始化进程属性")
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setpgroup(&attributes, 0), "设置进程组")
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)), "设置进程标志")

        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions), "初始化进程文件操作")
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0), "设置标准输入")
        try check(posix_spawn_file_actions_adddup2(&actions, output.writer, STDOUT_FILENO), "设置标准输出")
        try check(posix_spawn_file_actions_adddup2(&actions, errors.writer, STDERR_FILENO), "设置标准错误")
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, request.directory), "设置工作目录")
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, request.directory), "设置工作目录")
        }
        #else
        try check(posix_spawn_file_actions_addchdir_np(&actions, request.directory), "设置工作目录")
        #endif

        var environment = ProcessInfo.processInfo.environment
        if Bundle.main.bundleURL.pathExtension == "app", let executable = Bundle.main.executableURL {
            let directory = executable.deletingLastPathComponent()
            let tool = directory.appendingPathComponent("axtool")
            if FileManager.default.isExecutableFile(atPath: tool.path) {
                let inherited = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
                environment["PATH"] = directory.path + (inherited.isEmpty ? "" : ":" + inherited)
            }
        }
        // Darwin does not inherit the parent environment when envp is nil.
        var arguments: [UnsafeMutablePointer<CChar>?] = [
            strdup("/bin/bash"), strdup("-c"), strdup(request.command), nil
        ]
        defer { for argument in arguments { free(argument) } }
        var variables: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for variable in variables { free(variable) } }
        guard !arguments.dropLast().contains(where: { $0 == nil }),
              !variables.dropLast().contains(where: { $0 == nil }) else {
            throw RelaySystemError("准备命令环境", ENOMEM)
        }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, "/bin/bash", &actions, &attributes, &arguments, &variables), "启动命令")
        return pid
    }

    private func check(_ code: Int32, _ operation: String) throws {
        if code != 0 { throw RelaySystemError(operation, code) }
    }

    private enum Interruption {
        case timeout, shutdown, openPipes

        var message: String? {
            switch self {
            case .timeout: return nil
            case .shutdown: return "中继退出，已中断正在执行的请求。请核对命令实际状态。"
            case .openPipes: return "命令已退出，但后台进程仍占用输出管道。中继已结束该进程组，返回已收集的输出。"
            }
        }
    }

    private func collect(pid: pid_t, output: RelayPipe, errors: RelayPipe, started: UInt64) -> RelayResult {
        let timeout = UInt64(request.timeout * 1_000_000_000)
        var exitedAt: UInt64?
        var interruption: Interruption?
        var termAt: UInt64 = 0
        var killAt: UInt64?
        var diagnostics: [String] = []
        var descriptors: [pollfd] = [
            pollfd(fd: output.reader, events: Int16(POLLIN), revents: 0),
            pollfd(fd: errors.reader, events: Int16(POLLIN), revents: 0)
        ]

        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if exitedAt == nil {
                // Reserve the group leader PID until group signaling has finished.
                var info = siginfo_t()
                if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 {
                    if info.si_pid != 0 { exitedAt = now }
                } else if errno != EINTR {
                    diagnostics.append(RelaySystemError("读取命令进程状态", errno).localizedDescription)
                    break
                }
            }

            if let message = output.drain() { diagnostics.append(message) }
            if let message = errors.drain() { diagnostics.append(message) }
            let pipesClosed = output.reader < 0 && errors.reader < 0

            if interruption == nil {
                if exitedAt != nil && pipesClosed { break }
                if isCancelled {
                    interruption = .shutdown
                } else if now - started >= timeout {
                    interruption = .timeout
                } else if let exitedAt, now - exitedAt >= 1_000_000_000 {
                    interruption = .openPipes
                }
                if interruption != nil {
                    termAt = now
                    signalGroup(pid, SIGTERM, diagnostics: &diagnostics)
                }
            } else if let killAt {
                if (exitedAt != nil && pipesClosed) || now - killAt >= 1_000_000_000 { break }
            } else if now - termAt >= 2_000_000_000 {
                // Other group members may still be alive after the shell exits.
                killAt = now
                signalGroup(pid, SIGKILL, diagnostics: &diagnostics)
            }

            descriptors[0].fd = output.reader
            descriptors[1].fd = errors.reader
            let descriptorCount = nfds_t(descriptors.count)
            _ = poll(&descriptors, descriptorCount, 50)
        }

        if let message = interruption?.message { diagnostics.append(message) }
        var exitCode = -1
        if exitedAt != nil {
            var status: Int32 = 0
            var waited: pid_t
            repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
            if waited == pid {
                let signal = Int(status & 0x7f)
                exitCode = signal == 0 ? Int((status >> 8) & 0xff) : 128 + signal
            } else {
                diagnostics.append(RelaySystemError("回收命令进程", errno).localizedDescription)
            }
        } else if killAt != nil {
            diagnostics.append("中继未能在清理期限内确认命令退出。")
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            }
        }
        if interruption == .shutdown { exitCode = -1 }
        let stderr = ([errors.text(label: "stderr")] + diagnostics).filter { !$0.isEmpty }.joined(separator: "\n")
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
        return RelayResult(exitCode: exitCode, stdout: output.text(label: "stdout"), stderr: stderr,
                           duration: (elapsed * 100).rounded() / 100, timedOut: interruption == .timeout)
    }

    private func signalGroup(_ pid: pid_t, _ signal: Int32, diagnostics: inout [String]) {
        if kill(-pid, signal) != 0 && errno != ESRCH {
            diagnostics.append(RelaySystemError("终止命令进程组", errno).localizedDescription)
        }
    }
}

/// Owns one pipe and retains a fixed-size byte window while the worker drains it.
private final class RelayPipe {
    private static let limit = 64 * 1024
    private(set) var reader: Int32 = -1
    private(set) var writer: Int32 = -1
    private var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    private var tail = [UInt8](repeating: 0, count: limit)
    private var next = 0
    private var retained = 0
    private var truncated = false

    init() throws {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { throw RelaySystemError("创建输出管道", errno) }

        // Avoid colliding with the standard descriptors in the child file actions.
        var configured = false
        defer {
            if !configured {
                for descriptor in descriptors { close(descriptor) }
            }
        }
        for index in descriptors.indices {
            let descriptor = descriptors[index]
            if descriptor <= STDERR_FILENO {
                let replacement = fcntl(descriptor, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
                guard replacement >= 0 else { throw RelaySystemError("设置输出管道", errno) }
                close(descriptor)
                descriptors[index] = replacement
            } else if fcntl(descriptor, F_SETFD, FD_CLOEXEC) == -1 {
                throw RelaySystemError("设置输出管道", errno)
            }
        }
        let flags = fcntl(descriptors[0], F_GETFL)
        guard flags != -1, fcntl(descriptors[0], F_SETFL, flags | O_NONBLOCK) != -1 else {
            throw RelaySystemError("设置管道的非阻塞读取", errno)
        }
        reader = descriptors[0]
        writer = descriptors[1]
        configured = true
    }

    deinit {
        closeReader()
        closeWriter()
    }

    private func closeReader() {
        if reader >= 0 {
            close(reader)
            reader = -1
        }
    }

    func closeWriter() {
        if writer >= 0 {
            close(writer)
            writer = -1
        }
    }

    func drain() -> String? {
        guard reader >= 0 else { return nil }
        // Bound each turn so busy stdout cannot starve stderr or the watchdog.
        for _ in 0..<4 {
            let count = buffer.withUnsafeMutableBytes { read(reader, $0.baseAddress, $0.count) }
            if count > 0 {
                append(count)
                continue
            }
            if count == 0 {
                closeReader()
                break
            }
            let code = errno
            if code == EINTR { continue }
            if code == EAGAIN || code == EWOULDBLOCK { break }
            closeReader()
            return RelaySystemError("读取命令输出", code).localizedDescription
        }
        return nil
    }

    private func append(_ count: Int) {
        let start = next
        let first = min(count, Self.limit - start)
        tail.withUnsafeMutableBytes { target in
            buffer.withUnsafeBytes { source in
                let head = UnsafeRawBufferPointer(rebasing: source[..<first])
                UnsafeMutableRawBufferPointer(rebasing: target[start..<(start + first)]).copyMemory(from: head)
                if count > first {
                    let rest = UnsafeRawBufferPointer(rebasing: source[first..<count])
                    UnsafeMutableRawBufferPointer(rebasing: target[..<(count - first)]).copyMemory(from: rest)
                }
            }
        }
        next = (start + count) % Self.limit
        if retained + count > Self.limit { truncated = true }
        retained = min(retained + count, Self.limit)
    }

    func text(label: String) -> String {
        let start = (next + Self.limit - retained) % Self.limit
        let first = min(retained, Self.limit - start)
        var bytes = Array(tail[start..<(start + first)])
        bytes.append(contentsOf: tail.prefix(retained - first))
        let streamTail = truncated ? bytes.drop(while: isContinuation) : bytes[...]
        let decoded = String(decoding: streamTail, as: UTF8.self)
        let expanded = decoded.utf8.count > Self.limit
        let text = expanded
            ? String(decoding: decoded.utf8.suffix(Self.limit).drop(while: isContinuation), as: UTF8.self)
            : decoded
        return truncated || expanded ? text + "\n[\(label) 截断到末尾64KB]" : text
    }

    private func isContinuation(_ byte: UInt8) -> Bool { byte & 0xc0 == 0x80 }
}
