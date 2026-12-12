import Darwin
import Foundation

/// 所有目录变更由同一条串行队列和目录锁保护。执行命令时不占用调度队列。
final class BridgeWatcher: @unchecked Sendable {
    enum LogKind { case info, warning }
    enum Phase: Equatable, Sendable { case off, waitingForLock, listening, draining, blocked, stopping }
    struct State: Equatable, Sendable {
        var phase: Phase = .off
        var enabled = false
        var runningIDs: [String] = []
        var queuedIDs: [String] = []
        var pendingCount = 0
        var error: String?
        var lastChecked: Date?
        var historyBytes: Int64 = 0
        var runningCount: Int { runningIDs.count }
        var queuedCount: Int { queuedIDs.count }
    }

    private static let requestSuffix = ".request.json"
    private static let resultSuffix = ".result.json"
    private static let rejectSuffix = ".reject.json"
    private static let receiptSuffix = ".receipt.json"
    private let root: URL
    private let scanInterval: TimeInterval
    private let maxConcurrentRequests: Int
    private let queue = DispatchQueue(label: "GeminiApprover.relay", qos: .utility)
    private let workers = DispatchQueue(label: "GeminiApprover.relay.workers", attributes: .concurrent)
    private let fm = FileManager.default
    private var timer: DispatchSourceTimer?
    private var enabled = false
    private var shuttingDown = false
    private var terminationHandlers: [@Sendable () -> Void] = []
    private var lockFD: Int32 = -1
    private var active: [String: RelayJob] = [:]
    private var pendingInMemory: [String: Data] = [:]
    private var reportedFailures: [String: String] = [:]
    private var log: (LogKind, String) -> Void = { _, _ in }
    private var stateHandler: (@MainActor @Sendable (State) -> Void)?
    private var state = State()
    private var retentionDays = 30
    private var nextCleanup = Date.distantPast
    private var preview: [String: FileStamp] = [:]
    private var startup: (date: Date, approved: Set<String>)?
    private var initialBatch: Set<String> = []

    // 关开关时立即废弃本轮领取资格，不让主线程等磁盘或进程。
    private let intentLock = NSLock()
    private var generation: UInt64 = 0
    private var currentGeneration: UInt64 = 0

    private func newGeneration() -> UInt64 {
        intentLock.lock()
        defer { intentLock.unlock() }
        generation &+= 1
        return generation
    }

    private var canClaim: Bool {
        intentLock.lock()
        defer { intentLock.unlock() }
        return enabled && generation == currentGeneration
    }

    private var inbox: URL { root.appendingPathComponent("inbox") }
    private var outbox: URL { root.appendingPathComponent("outbox") }
    private var archive: URL { root.appendingPathComponent("done") }
    private var rejected: URL { archive.appendingPathComponent("rejected") }
    private var skipped: URL { root.appendingPathComponent("skipped") }
    private var used: URL { root.appendingPathComponent("used") }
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

    func setLogger(_ logger: @escaping @Sendable (LogKind, String) -> Void) {
        queue.async { self.log = logger }
    }

    func setStateHandler(_ handler: @escaping @MainActor @Sendable (State) -> Void) {
        queue.async {
            self.stateHandler = handler
            self.emit()
        }
    }

    private func warnOnce(_ key: String, _ message: String) {
        if reportedFailures.updateValue(message, forKey: key) != message { log(.warning, message) }
    }

    private func emit() {
        state.enabled = enabled
        state.runningIDs = active.keys.sorted()
        state.error = reportedFailures.sorted { $0.key < $1.key }.first?.value
        if shuttingDown && !active.isEmpty { state.phase = .stopping }
        else if reportedFailures["lock"] != nil { state.phase = .waitingForLock }
        else if state.error != nil { state.phase = .blocked }
        else if enabled && lockFD >= 0 { state.phase = .listening }
        else if !active.isEmpty || (lockFD >= 0 && state.pendingCount > 0) { state.phase = .draining }
        else { state.phase = .off }
        if let handler = stateHandler {
            let snapshot = state
            DispatchQueue.main.async { handler(snapshot) }
        }
    }

    fileprivate struct FileStamp: Equatable {
        let device: dev_t
        let inode: UInt64
        let created: Date
        let modified: Date
        let size: UInt64

        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw RelaySystemError(L("无法检查请求文件"), errno) }
            self.init(info)
        }

        init(_ info: stat) {
            func date(_ stamp: timespec) -> Date {
                Date(timeIntervalSince1970: Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1_000_000_000)
            }
            device = info.st_dev
            inode = info.st_ino
            created = date(info.st_birthtimespec)
            modified = date(info.st_mtimespec)
            size = UInt64(max(info.st_size, 0))
        }
    }

    /// 只查看收件箱，不创建目录、不获取执行锁，也不执行请求。
    func inspectQueue(_ completion: @escaping @MainActor @Sendable (Result<[String], Error>) -> Void) {
        queue.async {
            let result = Result { () throws -> [String] in
                let ids = try self.queueIDs()
                var entries: [String: FileStamp] = [:]
                for id in ids {
                    entries[id] = try FileStamp(self.inbox.appendingPathComponent(id + Self.requestSuffix))
                }
                self.preview = entries
                self.state.queuedIDs = ids
                try self.readPendingCountWhenIdle()
                self.reportedFailures.removeValue(forKey: "scan")
                return ids
            }
            if case let .failure(error) = result {
                self.preview.removeAll()
                self.warnOnce("scan", error.localizedDescription)
            }
            self.state.lastChecked = Date()
            self.emit()
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 只在用户选择一项后读取该请求。正文和预览均不进入日志或状态广播。
    func inspectRequest(_ id: String, completion: @escaping @MainActor @Sendable (Result<String, Error>) -> Void) {
        queue.async {
            let result = Result { () throws -> String in
                guard !self.enabled, !self.shuttingDown, let stamp = self.preview[id], RelayRequest.validID(id) else {
                    throw RelayPreviewError.unlisted
                }
                let file = self.inbox.appendingPathComponent(id + Self.requestSuffix)
                guard try self.directoryExists(self.root), try self.directoryExists(self.inbox),
                      (try? FileStamp(file)) == stamp else { throw RelayPreviewError.changed }
                let fields = try RelayRequest.fields(at: file, inspecting: stamp)
                guard (try? FileStamp(file)) == stamp else { throw RelayPreviewError.changed }
                let request = try RelayRequest(fields: fields, id: id)
                let seconds = Int(exactly: request.timeout).map(String.init) ?? String(request.timeout)
                let text = request.command.unicodeScalars
                let excerpt = text.prefix(4096)
                let hint = excerpt.endIndex == text.endIndex ? "" :
                    "\n\n" + L("预览已截断。请查看完整请求文件后再决定是否执行。") + "\n" + file.path
                return L("工作目录  %@", request.directory) + "\n"
                    + L("超时  %@秒", seconds) + "\n\n"
                    + L("命令原文") + "\n" + String(excerpt) + hint
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func refresh() {
        queue.async {
            self.readQueueStatus()
            do {
                self.state.historyBytes = try self.historySize()
                self.reportedFailures.removeValue(forKey: "history")
            } catch { self.warnOnce("history", error.localizedDescription) }
            self.emit()
        }
    }

    func setRetentionDays(_ days: Int) {
        queue.async {
            self.retentionDays = max(0, days)
            self.nextCleanup = .distantPast
        }
    }

    /// 在关闭中继时也可以清理历史，永远不领取任务。
    func clearHistory(_ completion: @escaping @MainActor @Sendable (Result<Int, Error>) -> Void) {
        queue.async {
            let result = Result { () throws -> Int in
                guard try self.directoryExists(self.root) else {
                    self.state.historyBytes = 0
                    return 0
                }
                let alreadyLocked = self.lockFD >= 0
                if !alreadyLocked, try !self.openRelay() {
                    throw RelaySystemError(L("另一实例正在使用中继目录"), EBUSY)
                }
                defer { if !alreadyLocked { self.releaseLock() } }
                let count = try self.cleanup(before: .distantFuture)
                self.state.historyBytes = try self.historySize()
                self.reportedFailures.removeValue(forKey: "cleanup")
                return count
            }
            self.emit()
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 已经审阅的批次有明确的许可集合，点击“开启”后新到的任务正常处理。
    func start(approvedQueuedIDs: Set<String> = []) {
        let generation = newGeneration()
        let requested = Date()
        queue.async {
            guard !self.shuttingDown else { return }
            self.currentGeneration = generation
            self.enabled = true
            self.startup = (requested, approvedQueuedIDs)
            self.initialBatch.removeAll()
            self.schedule()
            self.tick()
        }
    }

    private func schedule() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + scanInterval, repeating: scanInterval, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    func stop() { stop(interrupt: false) }

    func interruptAll() { stop(interrupt: true) }

    func interrupt(ids: Set<String>) {
        queue.async {
            for id in ids { self.active[id]?.cancel() }
        }
    }

    private func stop(interrupt: Bool) {
        _ = newGeneration()
        queue.async {
            self.enabled = false
            self.startup = nil
            self.initialBatch.removeAll()
            self.preview.removeAll()
            self.reportedFailures.removeValue(forKey: "lock")
            self.reportedFailures.removeValue(forKey: "startup")
            if interrupt { for job in self.active.values { job.cancel() } }
            self.readQueueStatus()
            self.settle()
        }
    }

    func shutdownAsync(interrupt: Bool, completion: @escaping @MainActor @Sendable () -> Void) {
        end(interrupt: interrupt) { DispatchQueue.main.async { completion() } }
    }

    // 供无界面入口与测试在退出进程前等待，不依赖主队列。
    func shutdown() {
        let finished = DispatchSemaphore(value: 0)
        end(interrupt: true) { finished.signal() }
        finished.wait()
    }

    private func end(interrupt: Bool, completion: @escaping @Sendable () -> Void) {
        _ = newGeneration()
        queue.async {
            self.enabled = false
            self.shuttingDown = true
            self.terminationHandlers.append(completion)
            self.timer?.cancel()
            self.timer = nil
            if interrupt { for job in self.active.values { job.cancel() } }
            if self.lockFD >= 0 { self.deliverResults() }
            self.settle()
        }
    }

    private func releaseLock() {
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
    }

    private func settle() {
        if !enabled && active.isEmpty && (shuttingDown || lockFD < 0 || state.pendingCount == 0) {
            timer?.cancel()
            timer = nil
            releaseLock()
        }
        emit()
        if shuttingDown && active.isEmpty {
            let handlers = terminationHandlers
            terminationHandlers.removeAll()
            for handler in handlers { handler() }
        }
    }

    private func readQueueStatus() {
        do {
            state.queuedIDs = try queueIDs()
            try readPendingCountWhenIdle()
            reportedFailures.removeValue(forKey: "scan")
        } catch { warnOnce("scan", L("无法读取收件箱：%@", error.localizedDescription)) }
        state.lastChecked = Date()
    }

    private func readPendingCountWhenIdle() throws {
        guard lockFD < 0 else { return }
        state.pendingCount = try directoryExists(pending)
            ? fm.contentsOfDirectory(atPath: pending.path).filter(Self.isOutcome).count : 0
    }

    private func queueIDs() throws -> [String] {
        guard try directoryExists(root), try directoryExists(inbox) else { return [] }
        return try fm.contentsOfDirectory(atPath: inbox.path).compactMap {
            $0.hasSuffix(Self.requestSuffix) ? String($0.dropLast(Self.requestSuffix.count)) : nil
        }.sorted()
    }

    private func tick() {
        guard !shuttingDown else { return }
        defer { settle() }
        readQueueStatus()
        if lockFD < 0 {
            guard canClaim else { return }
            do {
                guard try openRelay() else {
                    warnOnce("lock", L("另一实例正在使用命令中继，等待它停止接收并完成投递"))
                    return
                }
                reportedFailures.removeValue(forKey: "startup")
                reportedFailures.removeValue(forKey: "lock")
                log(.info, L("命令中继已启动"))
                recoverInterruptedRequests()
            } catch {
                reportedFailures.removeValue(forKey: "lock")
                warnOnce("startup", L("无法启动命令中继：%@", error.localizedDescription))
                return
            }
        }

        deliverResults()
        if Date() >= nextCleanup {
            do {
                let cutoff = retentionDays > 0
                    ? Date().addingTimeInterval(-Double(retentionDays) * 86400) : .distantPast
                _ = try cleanup(before: cutoff)
                state.historyBytes = try historySize()
                reportedFailures.removeValue(forKey: "cleanup")
                nextCleanup = Date().addingTimeInterval(86400)
            } catch {
                warnOnce("cleanup", L("无法维护历史记录：%@", error.localizedDescription))
                nextCleanup = Date().addingTimeInterval(60)
            }
        }
        guard canClaim, reportedFailures["scan"] == nil else { return }

        if let batch = startup {
            // 首次枚举与用户点击“开启”之间也可能已有新文件。旧批次即使排队多轮，
            // 也要在实际领取时核查是否仍为当时确认的文件。
            initialBatch = Set(state.queuedIDs.filter { id in
                if preview[id] != nil { return true }
                let url = inbox.appendingPathComponent(id + Self.requestSuffix)
                guard let stamp = try? FileStamp(url) else { return true }
                return stamp.created <= batch.date
            })
            preview = preview.filter { batch.approved.contains($0.key) && initialBatch.contains($0.key) }
            startup = nil
        }

        // 即便输入全是无效文件，也限制每轮解析和落盘的次数。
        var claimed = Set<String>()
        for id in state.queuedIDs.prefix(16) {
            guard canClaim, active.count < maxConcurrentRequests,
                  pendingInMemory.count < maxConcurrentRequests else { break }
            if claim(id) {
                initialBatch.remove(id)
                preview.removeValue(forKey: id)
                claimed.insert(id)
            }
        }
        state.queuedIDs.removeAll { claimed.contains($0) }
        if !pendingInMemory.isEmpty { deliverResults() }
    }
}

// MARK: - 私有目录、归档和进程调度

private extension BridgeWatcher {
    func directoryExists(_ directory: URL) throws -> Bool {
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            if errno == ENOENT { return false }
            throw RelaySystemError(L("无法读取中继目录"), errno)
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid() else {
            throw RelaySystemError(L("中继路径须为当前用户拥有的真实目录"), EINVAL)
        }
        return true
    }

    private func prepareDirectory(_ directory: URL) throws {
        if try !directoryExists(directory) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        }
        let fd = open(directory.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY)
        guard fd >= 0 else { throw RelaySystemError(L("无法打开中继目录"), errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & 0o777 == 0o700) || fchmod(fd, 0o700) == 0 else {
            throw RelaySystemError(L("无法收紧中继目录权限"), errno)
        }
    }

    private func openRelay() throws -> Bool {
        try prepareDirectory(root)
        let lockPath = root.appendingPathComponent(".watcher.lock").path
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw RelaySystemError(L("无法打开中继锁"), errno) }
        defer { if lockFD != descriptor { close(descriptor) } }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EWOULDBLOCK { return false }
            throw RelaySystemError(L("无法锁定中继目录"), code)
        }
        for directory in [inbox, archive, rejected, skipped, used, inFlight, pending] {
            try prepareDirectory(directory)
        }
        lockFD = descriptor
        return true
    }

    private func recoverInterruptedRequests() {
        do {
            for file in try fm.contentsOfDirectory(atPath: inFlight.path) where file.hasSuffix(Self.requestSuffix) {
                let base = String(file.dropLast(Self.requestSuffix.count))
                let result = base + Self.resultSuffix
                let source = exists(file, in: skipped) ? skipped : archive
                if !exists(file, in: source) || isRegularFile(result, in: outbox) || isRegularFile(result, in: pending) {
                    clearMarker(for: result)
                } else {
                    let token = try? RelayRequest.fields(at: source.appendingPathComponent(file))["submission_id"] as? String
                    let reason = L("中继在请求完成前退出或结果缺失。请核对实际状态，再决定是否用新请求名重试。")
                    log(.warning, L("中继 [%@] 缺少结果，已标记为中断", Self.displayID(base)))
                    let failure = source == skipped ? RelayResult.skipped : .failure(reason, status: .interrupted)
                    stage(failure, id: base, token: token)
                }
            }
            reportedFailures.removeValue(forKey: "recover")
        } catch {
            warnOnce("recover", L("无法核对中继请求：%@", error.localizedDescription))
        }
    }

    private func claim(_ base: String) -> Bool {
        let file = base + Self.requestSuffix
        let source = inbox.appendingPathComponent(file)
        let reviewed = preview[base]
        let skip = initialBatch.contains(base) && (reviewed == nil || (try? FileStamp(source)) != reviewed)
        let destination = (skip ? skipped : archive).appendingPathComponent(file)
        let result = base + Self.resultSuffix
        let duplicate = active[base] != nil || [archive, skipped, used].contains { exists(file, in: $0) }
            || isRegularFile(result, in: outbox) || isRegularFile(result, in: pending) || pendingInMemory[result] != nil
        do {
            guard canClaim else { return false }
            if duplicate {
                let rejectedFile = rejected.appendingPathComponent(UUID().uuidString + Self.requestSuffix)
                try fm.moveItem(at: source, to: rejectedFile)
                let token = try? RelayRequest.fields(at: rejectedFile)["submission_id"] as? String
                let reason = L("请求名已使用，重复提交已拒绝。请使用新的请求名。")
                stage(.failure(reason, status: .rejected), id: base, token: token)
                log(.warning, L("中继 [%@] 拒绝重复请求", Self.displayID(base)))
            } else {
                try writePrivate(Data(), to: inFlight.appendingPathComponent(file))
                do {
                    guard canClaim else { clearMarker(for: result); return false }
                    try fm.moveItem(at: source, to: destination)
                } catch {
                    clearMarker(for: result)
                    throw error
                }
                if skip || (reviewed != nil && (try? FileStamp(destination)) != reviewed) {
                    let token = try? RelayRequest.fields(at: destination)["submission_id"] as? String
                    stage(.skipped, id: base, token: token)
                    log(.info, L("中继 [%@] 已跳过", Self.displayID(base)))
                } else {
                    execute(destination, base: base)
                }
            }
            reportedFailures.removeValue(forKey: "claim:" + file)
            return true
        } catch {
            if fm.fileExists(atPath: source.path) {
                warnOnce("claim:" + file, L("中继 [%@] 无法归档请求：%@", Self.displayID(base), error.localizedDescription))
            }
            return false
        }
    }

    private static func displayID(_ id: String) -> String {
        RelayRequest.validID(id) ? id : L("无效ID")
    }

    private func execute(_ file: URL, base: String) {
        var token: String?
        do {
            let fields = try RelayRequest.fields(at: file)
            token = fields["submission_id"] as? String
            let request = try RelayRequest(fields: fields, id: base)
            guard canClaim else {
                stage(.failure(L("停止接收，请求未启动。"), status: .interrupted), id: base, token: token)
                return
            }
            let job = RelayJob(request)
            active[base] = job
            log(.info, L("中继执行 [%@]", base))
            workers.async {
                let result = job.run()
                self.queue.async {
                    self.active.removeValue(forKey: base)
                    self.stage(result, id: base, token: request.submissionID)
                    self.deliverResults()
                    let delivered = self.isRegularFile(base + Self.resultSuffix, in: self.outbox)
                    let detail = L("%@，exit=%lld，%@秒", result.status.label,
                                   Int64(result.exitCode), String(result.duration))
                    self.log(delivered && result.status == .success ? .info : .warning,
                             delivered ? L("中继 [%@] %@", base, detail)
                                       : L("中继 [%@] %@，结果待投递", base, detail))
                    self.settle()
                }
            }
        } catch {
            log(.warning, L("中继 [%@] 请求无效", Self.displayID(base)))
            stage(.failure(error.localizedDescription, status: .invalid), id: base, token: token)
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
            reportedFailures.removeValue(forKey: "marker:" + result)
            return true
        } catch {
            warnOnce("marker:" + result, L("中继暂时无法清除请求记录：%@", error.localizedDescription))
            return false
        }
    }

    // 在同一私有目录写完、关掉文件后才公布文件名，读者不会读到半份JSON。
    private func writePrivate(_ data: Data, to path: URL) throws {
        let tmp = path.deletingLastPathComponent().appendingPathComponent(".relay-" + UUID().uuidString)
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw RelaySystemError(L("无法创建中继临时文件"), errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? fm.removeItem(at: tmp) }
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(tmp.path, path.path) == 0 else { throw RelaySystemError(L("无法公布中继文件"), errno) }
    }
}

// MARK: - 结果暂存和投递

private extension BridgeWatcher {
    func stage(_ result: RelayResult, id: String, token: String?) {
        var response = result
        response.requestID = id
        if let token, RelayRequest.validToken(token), RelayRequest.validID(id) { response.submissionID = token }
        // 复用请求ID时，每次拒绝都须能独立送达，不覆盖原任务。
        let suffix = result.status == .rejected
            ? (response.submissionID.map { "." + $0 + Self.receiptSuffix } ?? Self.rejectSuffix)
            : Self.resultSuffix
        do { pendingInMemory[id + suffix] = try JSONEncoder().encode(response) }
        catch { warnOnce("encode:" + id, L("中继无法编码结果")) }
    }

    private func deliverResults() {
        for (file, data) in pendingInMemory {
            do {
                try writePrivate(data, to: pending.appendingPathComponent(file))
                pendingInMemory.removeValue(forKey: file)
                reportedFailures.removeValue(forKey: "stage:" + file)
            } catch {
                warnOnce("stage:" + file, L("中继暂存失败，会重试：%@", error.localizedDescription))
            }
        }

        var files: [String]
        do {
            files = try fm.contentsOfDirectory(atPath: pending.path).filter(Self.isOutcome)
            reportedFailures.removeValue(forKey: "pending")
        } catch {
            files = []
            warnOnce("pending", L("中继无法读取待投递结果，会重试：%@", error.localizedDescription))
        }
        state.pendingCount = files.count + pendingInMemory.count
        do {
            try prepareDirectory(outbox)
            reportedFailures.removeValue(forKey: "outbox")
        } catch {
            warnOnce("outbox", L("中继无法写入结果目录，会重试：%@", error.localizedDescription))
            return
        }
        for file in files.prefix(32) {
            let staged = pending.appendingPathComponent(file)
            do {
                guard isRegularFile(file, in: pending) else { throw RelaySystemError(L("无法读取暂存文件"), EINVAL) }
                try publish(Data(contentsOf: staged), as: file)
                if clearMarker(for: file) {
                    try fm.removeItem(at: staged)
                    state.pendingCount -= 1
                }
            } catch {
                warnOnce("publish:" + file, L("中继写入结果失败，会重试：%@", error.localizedDescription))
            }
        }
        for (file, data) in pendingInMemory {
            do {
                try publish(data, as: file)
                if clearMarker(for: file) {
                    pendingInMemory.removeValue(forKey: file)
                    state.pendingCount -= 1
                }
                reportedFailures.removeValue(forKey: "stage:" + file)
            } catch {
                warnOnce("publish:" + file, L("中继写入结果失败，会重试：%@", error.localizedDescription))
            }
        }
    }

    private func publish(_ data: Data, as file: String) throws {
        // 首先发布指定批次的回执。非重复请求的兼容结果始终只写一次。
        if let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let id = fields["request_id"] as? String, RelayRequest.validID(id),
           let token = fields["submission_id"] as? String, RelayRequest.validToken(token) {
            let receipt = id + "." + token + Self.receiptSuffix
            if !isRegularFile(receipt, in: outbox) {
                try writePrivate(data, to: outbox.appendingPathComponent(receipt))
            }
            if file.hasSuffix(Self.receiptSuffix) {
                try writePrivate(data, to: outbox.appendingPathComponent(id + Self.rejectSuffix))
            }
        }
        if file.hasSuffix(Self.rejectSuffix) || !isRegularFile(file, in: outbox) {
            try writePrivate(data, to: outbox.appendingPathComponent(file))
        }
        reportedFailures.removeValue(forKey: "publish:" + file)
    }

    private static func isOutcome(_ file: String) -> Bool {
        file.hasSuffix(resultSuffix) || file.hasSuffix(rejectSuffix) || file.hasSuffix(receiptSuffix)
    }

    private static func outcomeID(_ name: String) -> String {
        if name.hasSuffix(receiptSuffix) {
            let body = name.dropLast(receiptSuffix.count)
            if let separator = body.lastIndex(of: ".") { return String(body[..<separator]) }
        }
        let suffix = name.hasSuffix(rejectSuffix) ? rejectSuffix : resultSuffix
        return String(name.dropLast(suffix.count))
    }
}

// MARK: - 归档保留和磁盘清理

private extension BridgeWatcher {
    func historyFiles(in directory: URL) throws -> [String] {
        // 投递路径被普通文件占用时仍可清理其他目录。不要删除或覆盖阻塞投递的文件。
        if directory == outbox, isRegularFile("outbox", in: root) { return [] }
        guard try directoryExists(directory) else { return [] }
        return try fm.contentsOfDirectory(atPath: directory.path).filter {
            (directory == outbox ? Self.isOutcome($0) : $0.hasSuffix(Self.requestSuffix))
                && isRegularFile($0, in: directory)
        }
    }

    private func historySize() throws -> Int64 {
        guard try directoryExists(root) else { return 0 }
        var total: Int64 = 0
        for directory in [archive, skipped, rejected, outbox] {
            for name in try historyFiles(in: directory) {
                total += Int64(try FileStamp(directory.appendingPathComponent(name)).size)
            }
        }
        return total
    }

    /// 先写去重凭据，再删正文。不动收件箱、在途记录、暂存结果或其他用户文件。
    private func cleanup(before cutoff: Date) throws -> Int {
        let inflightIDs = try fm.contentsOfDirectory(atPath: inFlight.path)
            .filter { $0.hasSuffix(Self.requestSuffix) }.map { String($0.dropLast(Self.requestSuffix.count)) }
        let pendingFiles = try fm.contentsOfDirectory(atPath: pending.path).filter(Self.isOutcome)
        let protected = Set(inflightIDs).union(active.keys).union(pendingFiles.map(Self.outcomeID))
            .union(pendingInMemory.keys.map(Self.outcomeID))
        var count = 0
        for directory in [archive, skipped, rejected, outbox] {
            // 老版拒绝归档按随机文件名保存，无法反查对应的待投递ID。
            if directory == rejected && (!pendingFiles.isEmpty || !pendingInMemory.isEmpty) { continue }
            for name in try historyFiles(in: directory) {
                let path = directory.appendingPathComponent(name)
                let id = directory == outbox ? Self.outcomeID(name) : String(name.dropLast(Self.requestSuffix.count))
                if protected.contains(id) { continue }
                let attrs = try fm.attributesOfItem(atPath: path.path)
                guard (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else { continue }
                if (attrs[.posixPermissions] as? NSNumber)?.intValue != 0o600 {
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
                }
                var modified = attrs[.modificationDate] as? Date ?? .distantFuture
                if directory == archive || directory == skipped {
                    let outcome = outbox.appendingPathComponent(id + Self.resultSuffix)
                    if let result = try? FileStamp(outcome) { modified = max(modified, result.modified) }
                }
                guard modified < cutoff else { continue }
                let key = id + Self.requestSuffix
                if directory != rejected && !exists(key, in: used) {
                    try writePrivate(Data(), to: used.appendingPathComponent(key))
                }
                try fm.removeItem(at: path)
                count += 1
            }
        }
        return count
    }
}

private struct RelaySystemError: LocalizedError {
    let operation: String
    let code: Int32

    // 在查找本地化消息之前保留系统调用返回的errno。
    init(_ operation: @autoclosure () -> String, _ code: Int32) {
        self.operation = operation()
        self.code = code
    }

    var errorDescription: String? {
        L("%@（%@，错误码%lld）", operation, String(cString: strerror(code)), Int64(code))
    }
}

private enum RelayPreviewError: LocalizedError {
    case unlisted, changed

    var errorDescription: String? {
        switch self {
        case .unlisted: return L("无法预览该请求。请从本次检查的旧任务列表中选择有效ID。")
        case .changed: return L("请求已更改或移除，请重新检查收件箱。")
        }
    }
}

private struct RelayRequest {
    let command: String
    let directory: String
    let timeout: Double
    let submissionID: String?
    private static let maxBytes = 1024 * 1024

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 120 && !id.contains("/")
            && id.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func validToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.count <= 80 && token.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func fields(at file: URL, inspecting expected: BridgeWatcher.FileStamp? = nil) throws -> [String: Any] {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw RelaySystemError(L("无法读取请求"), errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1 else {
            throw RelaySystemError(L("请求须为当前用户的普通文件"), EINVAL)
        }
        if let expected {
            guard BridgeWatcher.FileStamp(info) == expected else { throw RelayPreviewError.changed }
        } else if fchmod(fd, 0o600) != 0 { throw RelaySystemError(L("无法设置已归档请求权限"), errno) }
        guard info.st_size <= maxBytes, let data = try handle.read(upToCount: maxBytes + 1),
              data.count <= maxBytes else { throw RelaySystemError(L("请求不能为空或超过1MiB"), EINVAL) }
        if let expected {
            guard fstat(fd, &info) == 0, BridgeWatcher.FileStamp(info) == expected else { throw RelayPreviewError.changed }
        }
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RelaySystemError(L("请求应为JSON对象"), EINVAL)
        }
        return fields
    }

    init(fields: [String: Any], id: String) throws {
        guard Self.validID(id) else { throw RelaySystemError(L("ID应为1至120字节且不能含控制字符"), EINVAL) }
        guard let command = fields["cmd"] as? String,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !command.utf8.contains(0) else {
            throw RelaySystemError(L("cmd应为非空命令"), EINVAL)
        }
        self.command = command
        if let value = fields["cwd"] {
            var isDirectory: ObjCBool = false
            guard let path = value as? String, path.hasPrefix("/"), !path.utf8.contains(0),
                  FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw RelaySystemError(L("cwd应为已存在目录的绝对路径"), EINVAL)
            }
            directory = path
        } else {
            directory = NSHomeDirectory()
        }
        if let value = fields["timeout"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue > 0, number.doubleValue <= 3600 else {
                throw RelaySystemError(L("timeout应为大于0且不超过3600的秒数"), EINVAL)
            }
            timeout = number.doubleValue
        } else {
            timeout = 300
        }
        if let value = fields["submission_id"] {
            guard let token = value as? String, Self.validToken(token) else {
                throw RelaySystemError(L("submission_id应为1至80个ASCII字母、数字、连字符或下划线"), EINVAL)
            }
            submissionID = token
        } else {
            submissionID = nil
        }
    }
}

private struct RelayResult: Encodable {
    enum Status: String, Encodable {
        case success, failed, timedOut = "timed_out", interrupted, invalid, rejected, skipped

        var label: String {
            switch self {
            case .success: return L("成功")
            case .failed: return L("执行失败")
            case .timedOut: return L("超时")
            case .interrupted: return L("已中断")
            case .invalid: return L("请求无效")
            case .rejected: return L("重复")
            case .skipped: return L("已跳过")
            }
        }
    }

    let exitCode: Int
    let stdout: String
    let stderr: String
    let duration: Double
    let timedOut: Bool
    let status: Status
    var requestID: String?
    var submissionID: String?

    enum CodingKeys: String, CodingKey {
        case exitCode = "exit_code"
        case stdout, stderr, status
        case duration = "duration_sec"
        case timedOut = "timed_out"
        case requestID = "request_id"
        case submissionID = "submission_id"
    }

    static func failure(_ message: String, status: Status = .failed) -> RelayResult {
        RelayResult(exitCode: -1, stdout: "", stderr: message, duration: 0, timedOut: false, status: status)
    }

    static var skipped: RelayResult { .failure(L("开启中继时已跳过此请求，未执行。"), status: .skipped) }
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
        if isCancelled { return .failure(L("已中断，请求未启动。"), status: .interrupted) }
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
        try check(posix_spawnattr_init(&attributes), L("无法初始化进程属性"))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setpgroup(&attributes, 0), L("无法设置进程组"))
        // GCD工作线程可能屏蔽SIGTERM，不能把这个屏蔽状态带进子进程。
        var mask = sigset_t()
        sigemptyset(&mask)
        try check(posix_spawnattr_setsigmask(&attributes, &mask), L("无法设置子进程信号掩码"))
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGTERM)
        try check(posix_spawnattr_setsigdefault(&attributes, &defaults), L("无法设置子进程终止信号"))
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)), L("无法设置进程标志"))

        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions), L("无法初始化进程文件操作"))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0), L("无法设置标准输入"))
        try check(posix_spawn_file_actions_adddup2(&actions, output.writer, STDOUT_FILENO), L("无法设置标准输出"))
        try check(posix_spawn_file_actions_adddup2(&actions, errors.writer, STDERR_FILENO), L("无法设置标准错误"))
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, request.directory), L("无法设置工作目录"))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, request.directory), L("无法设置工作目录"))
        }
        #else
        try check(posix_spawn_file_actions_addchdir_np(&actions, request.directory), L("无法设置工作目录"))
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
            throw RelaySystemError(L("无法准备命令环境"), ENOMEM)
        }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, "/bin/bash", &actions, &attributes, &arguments, &variables), L("无法启动命令"))
        return pid
    }

    private func check(_ code: Int32, _ operation: @autoclosure () -> String) throws {
        if code != 0 { throw RelaySystemError(operation(), code) }
    }

    private enum Interruption {
        case timeout, shutdown, openPipes

        var message: String? {
            switch self {
            case .timeout: return nil
            case .shutdown: return L("已中断正在执行的请求。请核对命令实际状态。")
            case .openPipes: return L("命令已退出，但后台进程仍占用输出管道。中继已结束该进程组，返回已收集的输出。")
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
                    diagnostics.append(RelaySystemError(L("无法读取命令进程状态"), errno).localizedDescription)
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
                diagnostics.append(RelaySystemError(L("无法回收命令进程"), errno).localizedDescription)
            }
        } else if killAt != nil {
            diagnostics.append(L("中继未能在清理期限内确认命令退出。"))
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            }
        }
        if interruption == .shutdown { exitCode = -1 }
        let stderr = ([errors.text(label: "stderr")] + diagnostics).filter { !$0.isEmpty }.joined(separator: "\n")
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
        return RelayResult(exitCode: exitCode, stdout: output.text(label: "stdout"), stderr: stderr,
                           duration: (elapsed * 100).rounded() / 100, timedOut: interruption == .timeout,
                           status: interruption == .timeout ? .timedOut : interruption == .shutdown ? .interrupted :
                               (exitCode == 0 ? .success : .failed))
    }

    private func signalGroup(_ pid: pid_t, _ signal: Int32, diagnostics: inout [String]) {
        if kill(-pid, signal) != 0 && errno != ESRCH {
            diagnostics.append(RelaySystemError(L("无法终止命令进程组"), errno).localizedDescription)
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
        guard pipe(&descriptors) == 0 else { throw RelaySystemError(L("无法创建输出管道"), errno) }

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
                guard replacement >= 0 else { throw RelaySystemError(L("无法设置输出管道"), errno) }
                close(descriptor)
                descriptors[index] = replacement
            } else if fcntl(descriptor, F_SETFD, FD_CLOEXEC) == -1 {
                throw RelaySystemError(L("无法设置输出管道"), errno)
            }
        }
        let flags = fcntl(descriptors[0], F_GETFL)
        guard flags != -1, fcntl(descriptors[0], F_SETFL, flags | O_NONBLOCK) != -1 else {
            throw RelaySystemError(L("无法设置管道的非阻塞读取"), errno)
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
            return RelaySystemError(L("无法读取命令输出"), code).localizedDescription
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
        return truncated || expanded ? text + "\n" + L("[%@已截断，仅保留末尾64KiB]", label) : text
    }

    private func isContinuation(_ byte: UInt8) -> Bool { byte & 0xc0 == 0x80 }
}
