import AppKit
@preconcurrency import ApplicationServices
import CryptoKit
import Foundation

enum ChatLoopPhase: Equatable, Sendable {
    case off, permissionRequired, waitingForApp, waitingForWindow, watching, runningCommand, limitReached
}

struct ChatLoopState: Equatable, Sendable {
    var phase: ChatLoopPhase = .off
    var status: String = ""
    var round: Int = 0
    var maxRounds: Int = 15
    var windowTitle: String = ""
}

struct ChatLoopCommand: Equatable, Sendable {
    let command: String
    let cwd: String
    let timeout: TimeInterval
}

enum ChatLoopParser {
    static let defaultTimeout: TimeInterval = 120
    static let maxOutputChars = 8000

    static func extractLastCommand(
        from text: String,
        defaultCwd: String,
        defaultTimeout: TimeInterval = ChatLoopParser.defaultTimeout
    ) -> ChatLoopCommand? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [String] = []
        var insideFence = false
        var fenceLen = 0
        var currentLines: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !insideFence {
                if trimmed.hasPrefix("```") {
                    let ticks = trimmed.prefix { $0 == "`" }.count
                    let lang = trimmed.dropFirst(ticks).trimmingCharacters(in: .whitespaces).lowercased()
                    if ticks >= 3 && lang == "bridge-cmd" {
                        insideFence = true
                        fenceLen = ticks
                        currentLines = []
                    }
                }
            } else {
                let ticks = trimmed.prefix { $0 == "`" }.count
                let rest = trimmed.dropFirst(ticks).trimmingCharacters(in: .whitespaces)
                if ticks >= fenceLen && rest.isEmpty {
                    let body = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { blocks.append(body) }
                    insideFence = false
                    fenceLen = 0
                    currentLines = []
                } else {
                    currentLines.append(line)
                }
            }
        }

        guard let rawBlock = blocks.last else { return nil }
        var cwd = expandPath(defaultCwd)
        var timeout = clampTimeout(defaultTimeout)
        var cmdLines: [String] = []
        var parsingHeader = true

        for line in rawBlock.components(separatedBy: "\n") {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if parsingHeader && stripped.isEmpty { continue }
            if parsingHeader && stripped.hasPrefix("#") {
                let directive = stripped.dropFirst().trimmingCharacters(in: .whitespaces)
                if directive.lowercased().hasPrefix("cwd:") {
                    let value = directive.dropFirst(4).trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty { cwd = expandPath(value) }
                    continue
                }
                if directive.lowercased().hasPrefix("timeout:") {
                    let value = directive.dropFirst(8).trimmingCharacters(in: .whitespaces)
                    if let parsed = Double(value) { timeout = clampTimeout(parsed) }
                    continue
                }
            }
            parsingHeader = false
            cmdLines.append(line)
        }

        let command = cmdLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return nil }
        return ChatLoopCommand(command: command, cwd: cwd, timeout: timeout)
    }

    static func expandPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return NSHomeDirectory() }
        return (trimmed as NSString).expandingTildeInPath
    }

    private static func clampTimeout(_ seconds: TimeInterval) -> TimeInterval {
        max(5, min(600, seconds))
    }

    static func truncateOutput(_ text: String, maxChars: Int = maxOutputChars) -> String {
        guard text.count > maxChars, maxChars >= 200 else { return text }
        let headCount = Int(Double(maxChars) * 0.4)
        let tailCount = max(100, maxChars - headCount - 80)
        let omitted = max(0, text.count - headCount - tailCount)
        let head = text.prefix(headCount)
        let tail = text.suffix(tailCount)
        return "\(head)\n\n... [truncated \(omitted) chars] ...\n\n\(tail)"
    }

    static func formatResult(
        round: Int,
        cwd: String,
        exitCode: Int32,
        timedOut: Bool,
        durationSeconds: Double,
        stdout: String,
        stderr: String
    ) -> String {
        let statusTag = timedOut ? "TIMEOUT(\(exitCode))" : "\(exitCode)"
        let duration = String(format: "%.1fs", max(0, durationSeconds))
        var parts = ["[bridge-result round=\(round) exit=\(statusTag) duration=\(duration) cwd=\(cwd)]"]
        let out = stdout.trimmingCharacters(in: .newlines)
        let err = stderr.trimmingCharacters(in: .newlines)
        if !out.isEmpty {
            parts.append("STDOUT:\n```text\n\(truncateOutput(out))\n```")
        }
        if !err.isEmpty {
            parts.append("STDERR:\n```text\n\(truncateOutput(err, maxChars: 3000))\n```")
        }
        if out.isEmpty && err.isEmpty {
            parts.append("(no output)")
        }
        return parts.joined(separator: "\n")
    }

    static func fingerprint(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func promptText(defaultCwd: String) -> String {
        let dir = expandPath(defaultCwd)
        return """
        你现在通过 GeminiApprover 的本机「对话模式编程」执行环连接到了我的 macOS 宿主机，可以直接读本地文件、改代码、跑编译、测试、git 和 adb。默认工作目录为 `\(dir)`。

        规则：
        1. 需要查看文件、搜索代码、修改文件或执行命令时，在回复末尾输出一个 ```bridge-cmd 代码块（bash 脚本，可选首行 `# cwd: 路径` 和 `# timeout: 秒数`）。
        2. 每轮只输出一个 ```bridge-cmd 代码块；我会自动在本机执行并把 `[bridge-result ...]` 回传给你，你根据真实输出继续下一轮。
        3. 改代码优先用精确脚本（如 `python3` / `git apply`）并跑编译或测试验证；不要猜文件内容，先读再改。
        4. 任务全部完成或需要我做决定时，不要输出 ```bridge-cmd 代码块，直接总结结果即可。

        我的任务是：
        """
    }
}

private struct ChatWindowSnapshot {
    let pid: pid_t
    let window: AXUIElement
    let title: String
    let isGenerating: Bool
    let copyButton: AXUIElement?
    let composer: AXUIElement?
    let composerText: String
    let sendButton: AXUIElement?
    let tailFingerprint: String
}

final class ChatLoopController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "GeminiApprover.chatloop", qos: .utility)
    private let lock = NSLock()
    private let maxRounds: Int
    private let pollIntervalMs: Int
    private let isTrusted: @Sendable () -> Bool

    private var timer: DispatchSourceTimer?
    private var active = false
    private var defaultCwd: String
    private var currentProcess: Process?
    private var lastState = ChatLoopState()

    // 仅在 queue 串行队列访问
    private var primedWindows = Set<String>()
    private var seenTailByWindow: [String: String] = [:]
    private var seenReplyHashByWindow: [String: String] = [:]
    private var wasGeneratingByWindow: [String: Bool] = [:]
    private var roundByWindow: [String: Int] = [:]
    private var limitLoggedWindows = Set<String>()

    var onState: (@Sendable (ChatLoopState) -> Void)?
    var onLog: (@Sendable (LogKind, String) -> Void)?

    init(
        defaultCwd: String = NSHomeDirectory(),
        maxRounds: Int = 15,
        pollIntervalMs: Int = 1500,
        isTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() }
    ) {
        self.defaultCwd = ChatLoopParser.expandPath(defaultCwd)
        self.maxRounds = maxRounds
        self.pollIntervalMs = pollIntervalMs
        self.isTrusted = isTrusted
    }

    func setDefaultCwd(_ path: String) {
        lock.lock()
        defaultCwd = ChatLoopParser.expandPath(path)
        lock.unlock()
    }

    private func currentDefaultCwd() -> String {
        lock.lock()
        defer { lock.unlock() }
        return defaultCwd
    }

    private func isActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func start() {
        lock.lock()
        guard !active else { lock.unlock(); return }
        active = true
        lock.unlock()

        let startState = ChatLoopState(phase: .waitingForWindow, status: L("正在连接Gemini窗口…"), round: 0, maxRounds: maxRounds, windowTitle: "")
        emitState(startState)
        emitLog(.bridge, L("对话编程 · 已开启（默认目录：%@）", URL(fileURLWithPath: currentDefaultCwd()).lastPathComponent))

        queue.async { [weak self] in
            guard let self else { return }
            self.primedWindows.removeAll()
            self.seenTailByWindow.removeAll()
            self.seenReplyHashByWindow.removeAll()
            self.wasGeneratingByWindow.removeAll()
            self.roundByWindow.removeAll()
            self.limitLoggedWindows.removeAll()
        }

        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(pollIntervalMs), leeway: .milliseconds(150))
        source.setEventHandler { [weak self] in
            self?.tick()
        }
        lock.lock()
        timer = source
        lock.unlock()
        source.resume()
    }

    func stop() {
        lock.lock()
        let wasActive = active
        active = false
        let existingTimer = timer
        timer = nil
        let proc = currentProcess
        currentProcess = nil
        lock.unlock()

        existingTimer?.cancel()
        if let proc, proc.isRunning {
            proc.terminate()
        }
        if wasActive {
            emitState(ChatLoopState(phase: .off, status: L("已关闭"), round: 0, maxRounds: maxRounds, windowTitle: ""))
            emitLog(.bridge, L("对话编程 · 已停止"))
        }
    }

    private func emitState(_ state: ChatLoopState) {
        lock.lock()
        let changed = state != lastState
        if changed { lastState = state }
        let handler = onState
        lock.unlock()
        if changed { handler?(state) }
    }

    private func emitLog(_ kind: LogKind, _ message: String) {
        lock.lock()
        let handler = onLog
        lock.unlock()
        handler?(kind, message)
    }

    // MARK: - AX 扫描

    private func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private func frame(of el: AXUIElement) -> CGRect? {
        guard let pos: CFTypeRef = attr(el, kAXPositionAttribute),
              let size: CFTypeRef = attr(el, kAXSizeAttribute),
              CFGetTypeID(pos) == AXValueGetTypeID(),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        var s = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &p),
              AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    private func buttonLabel(_ el: AXUIElement) -> String? {
        if let d: String = attr(el, kAXDescriptionAttribute), !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return d
        }
        if let t: String = attr(el, kAXTitleAttribute), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return t
        }
        return nil
    }

    private static func normalizedLabel(_ text: String) -> String {
        text.prefix { !"，,（(".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isCopyResponseButton(_ text: String) -> Bool {
        let label = normalizedLabel(text)
        return ["复制回答", "copy response", "copy"].contains(label)
    }

    private static func isStopButton(_ text: String) -> Bool {
        let label = normalizedLabel(text)
        return ["停止", "停止回复", "停止生成", "stop", "stop response", "stop generating"].contains(label)
    }

    private static func isContinueButton(_ text: String) -> Bool {
        let label = normalizedLabel(text)
        return label == "继续" || label == "continue"
    }

    private static func isSendButton(_ el: AXUIElement, label: String?, identifier: String?) -> Bool {
        if identifier == "send_button" { return true }
        guard let label else { return false }
        let norm = normalizedLabel(label)
        return ["发送", "发送消息", "提交", "send", "send message", "submit"].contains(norm)
    }

    private func scanWindow() -> ChatWindowSnapshot? {
        guard let pid = findGemini() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        let window: AXUIElement
        if let main: AXUIElement = attr(app, kAXMainWindowAttribute) {
            window = main
        } else if let windows: [AXUIElement] = attr(app, kAXWindowsAttribute), let first = windows.first {
            window = first
        } else {
            return nil
        }

        let title: String = attr(window, kAXTitleAttribute) ?? ""
        let viewport = frame(of: window)

        var isGenerating = false
        var bestCopy: (el: AXUIElement, y: CGFloat)?
        var bestComposer: (el: AXUIElement, text: String, y: CGFloat)?
        var sendById: AXUIElement?
        var sendByLabel: AXUIElement?
        var texts: [(text: String, y: CGFloat, order: Int)] = []
        var order = 0

        func visit(_ parent: AXUIElement, depth: Int) {
            guard depth < 70, let children: [AXUIElement] = attr(parent, kAXChildrenAttribute) else { return }
            let hasContinueSibling = children.contains { sibling in
                guard (attr(sibling, kAXRoleAttribute) as String?) == kAXButtonRole,
                      let label = buttonLabel(sibling) else { return false }
                return Self.isContinueButton(label)
            }
            for child in children {
                guard let role: String = attr(child, kAXRoleAttribute),
                      role != kAXOutlineRole, role != kAXToolbarRole, role != kAXWindowRole, role != kAXImageRole else { continue }
                let rect = frame(of: child)
                if let viewport, !viewport.isEmpty, let rect, !rect.isEmpty, !rect.intersects(viewport) { continue }

                if role == kAXButtonRole {
                    let enabled = (attr(child, kAXEnabledAttribute) as Bool?) != false
                    let label = buttonLabel(child)
                    let ident: String? = attr(child, kAXIdentifierAttribute)
                    if enabled {
                        if !hasContinueSibling, let label, Self.isStopButton(label) {
                            isGenerating = true
                        }
                        if let label, Self.isCopyResponseButton(label) {
                            let y = rect?.minY ?? CGFloat(order)
                            if bestCopy == nil || y >= bestCopy!.y {
                                bestCopy = (child, y)
                            }
                        }
                        if ident == "send_button" {
                            sendById = child
                        } else if sendByLabel == nil && Self.isSendButton(child, label: label, identifier: ident) {
                            sendByLabel = child
                        }
                    }
                    continue
                }

                if role == kAXTextAreaRole {
                    var settable = DarwinBoolean(false)
                    let isSettable = AXUIElementIsAttributeSettable(child, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
                    let enabled = (attr(child, kAXEnabledAttribute) as Bool?) != false
                    let value = (attr(child, kAXValueAttribute) as String?) ?? ""
                    if isSettable && enabled {
                        let y = rect?.minY ?? CGFloat.greatestFiniteMagnitude
                        if bestComposer == nil || y >= bestComposer!.y {
                            bestComposer = (child, value, y)
                        }
                        continue
                    }
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && trimmed != "\u{FFFC}" {
                        texts.append((trimmed, rect?.minY ?? CGFloat(order), order))
                        order += 1
                    }
                    continue
                }

                if role == kAXStaticTextRole {
                    let value = ((attr(child, kAXValueAttribute) as String?) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty && value != "\u{FFFC}" {
                        texts.append((value, rect?.minY ?? CGFloat(order), order))
                        order += 1
                    }
                    continue
                }

                visit(child, depth: depth + 1)
            }
        }

        visit(window, depth: 0)
        let sortedTail = texts.sorted { a, b in a.y != b.y ? a.y < b.y : a.order < b.order }
            .suffix(6)
            .map(\.text)
            .joined(separator: "\n")
        let tailFingerprint = ChatLoopParser.fingerprint("\(bestCopy?.y ?? -1)|\(sortedTail)")

        return ChatWindowSnapshot(
            pid: pid,
            window: window,
            title: title,
            isGenerating: isGenerating,
            copyButton: bestCopy?.el,
            composer: bestComposer?.el,
            composerText: bestComposer?.text ?? "",
            sendButton: sendById ?? sendByLabel,
            tailFingerprint: tailFingerprint
        )
    }

    // MARK: - 剪贴板安全读取最新回复

    private func copyLatestReply(button: AXUIElement) -> String? {
        var savedItems: [[NSPasteboard.PasteboardType: Data]] = []
        var initialChangeCount = 0

        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            initialChangeCount = pb.changeCount
            for item in pb.pasteboardItems ?? [] {
                var dict: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) {
                        dict[type] = data
                    }
                }
                if !dict.isEmpty { savedItems.append(dict) }
            }
        }

        let err = AXUIElementPerformAction(button, kAXPressAction as CFString)
        guard err == .success else { return nil }

        var copied: String?
        for _ in 0..<9 {
            Thread.sleep(forTimeInterval: 0.05)
            guard isActive() else { break }
            var changed = false
            var text: String?
            DispatchQueue.main.sync {
                let pb = NSPasteboard.general
                if pb.changeCount != initialChangeCount {
                    changed = true
                    text = pb.string(forType: .string)
                }
            }
            if changed {
                copied = text
                break
            }
        }

        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            pb.clearContents()
            if !savedItems.isEmpty {
                let restored: [NSPasteboardItem] = savedItems.map { dict in
                    let item = NSPasteboardItem()
                    for (type, data) in dict {
                        item.setData(data, forType: type)
                    }
                    return item
                }
                pb.writeObjects(restored)
            }
        }

        return copied
    }

    // MARK: - 本地命令执行

    private struct ExecResult {
        let exitCode: Int32
        let timedOut: Bool
        let duration: Double
        let stdout: String
        let stderr: String
    }

    private func runCommand(_ spec: ChatLoopCommand) -> ExecResult {
        let started = ProcessInfo.processInfo.systemUptime
        var isDir = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: spec.cwd, isDirectory: &isDir), isDir.boolValue else {
            return ExecResult(exitCode: 2, timedOut: false, duration: 0, stdout: "", stderr: "cwd does not exist: \(spec.cwd)")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-lc", spec.command]
        process.currentDirectoryURL = URL(fileURLWithPath: spec.cwd, isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        var outData = Data()
        var errData = Data()
        let readGroup = DispatchGroup()
        let readQueue = DispatchQueue(label: "GeminiApprover.chatloop.io", attributes: .concurrent)

        do {
            try process.run()
        } catch {
            return ExecResult(exitCode: 127, timedOut: false, duration: 0, stdout: "", stderr: error.localizedDescription)
        }

        lock.lock()
        currentProcess = process
        lock.unlock()

        readGroup.enter()
        readQueue.async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        readQueue.async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let deadline = started + spec.timeout
        var timedOut = false
        while process.isRunning {
            if !isActive() {
                process.terminate()
                break
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                timedOut = true
                process.terminate()
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        process.waitUntilExit()
        _ = readGroup.wait(timeout: .now() + 2)

        lock.lock()
        if currentProcess === process { currentProcess = nil }
        lock.unlock()

        let duration = ProcessInfo.processInfo.systemUptime - started
        let stdout = String(data: outData, encoding: .utf8) ?? String(decoding: outData, as: UTF8.self)
        let stderr = String(data: errData, encoding: .utf8) ?? String(decoding: errData, as: UTF8.self)
        return ExecResult(
            exitCode: timedOut ? 124 : process.terminationStatus,
            timedOut: timedOut,
            duration: duration,
            stdout: stdout,
            stderr: stderr
        )
    }

    // MARK: - 后台回传到 Gemini 输入框

    private func sendBack(text: String, expectedTitle: String) -> Bool {
        guard isActive(), let snap = scanWindow() else { return false }
        guard snap.title == expectedTitle, !snap.isGenerating, let composer = snap.composer else { return false }
        guard snap.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            emitLog(.warning, L("对话编程 · 输入框有未发送草稿，已跳过自动回传"))
            return false
        }

        _ = AXUIElementSetAttributeValue(composer, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard AXUIElementSetAttributeValue(composer, kAXValueAttribute as CFString, text as NSString) == .success else {
            return false
        }
        Thread.sleep(forTimeInterval: 0.18)

        if let refreshed = scanWindow(), let sendBtn = refreshed.sendButton {
            if AXUIElementPerformAction(sendBtn, kAXPressAction as CFString) == .success {
                return true
            }
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false) else {
            return false
        }
        down.postToPid(snap.pid)
        up.postToPid(snap.pid)
        return true
    }

    // MARK: - 主循环

    private func tick() {
        guard isActive() else { return }
        guard isTrusted() else {
            emitState(ChatLoopState(phase: .permissionRequired, status: L("需要辅助功能权限"), round: 0, maxRounds: maxRounds, windowTitle: ""))
            return
        }
        guard let snap = scanWindow() else {
            let phase: ChatLoopPhase = findGemini() == nil ? .waitingForApp : .waitingForWindow
            let msg = phase == .waitingForApp ? L("等待Gemini启动") : L("请在Gemini打开对话窗口")
            emitState(ChatLoopState(phase: phase, status: msg, round: 0, maxRounds: maxRounds, windowTitle: ""))
            return
        }

        let windowKey = snap.title.isEmpty ? "default" : snap.title
        let currentRound = roundByWindow[windowKey] ?? 0

        if snap.isGenerating {
            wasGeneratingByWindow[windowKey] = true
            emitState(ChatLoopState(phase: .watching, status: L("Gemini正在回复…"), round: currentRound, maxRounds: maxRounds, windowTitle: snap.title))
            return
        }

        // 首次见到该窗口：仅记录基线，绝不误执行历史回复。
        if !primedWindows.contains(windowKey) {
            primedWindows.insert(windowKey)
            seenTailByWindow[windowKey] = snap.tailFingerprint
            if let copyBtn = snap.copyButton, let initialText = copyLatestReply(button: copyBtn) {
                seenReplyHashByWindow[windowKey] = ChatLoopParser.fingerprint(initialText)
            }
            emitState(ChatLoopState(phase: .watching, status: L("等待新回复中的命令…"), round: 0, maxRounds: maxRounds, windowTitle: snap.title))
            return
        }

        let finishedGenerating = wasGeneratingByWindow[windowKey] == true
        let tailChanged = seenTailByWindow[windowKey] != snap.tailFingerprint
        guard finishedGenerating || tailChanged else {
            if currentRound >= maxRounds {
                emitState(ChatLoopState(phase: .limitReached, status: L("已达连续%lld轮上限，请手动介入", Int64(maxRounds)), round: currentRound, maxRounds: maxRounds, windowTitle: snap.title))
            } else {
                emitState(ChatLoopState(phase: .watching, status: L("等待新回复中的命令…"), round: currentRound, maxRounds: maxRounds, windowTitle: snap.title))
            }
            return
        }

        wasGeneratingByWindow[windowKey] = false
        seenTailByWindow[windowKey] = snap.tailFingerprint

        guard let copyBtn = snap.copyButton else { return }
        guard let replyText = copyLatestReply(button: copyBtn), !replyText.isEmpty else { return }

        let replyHash = ChatLoopParser.fingerprint(replyText)
        if seenReplyHashByWindow[windowKey] == replyHash { return }
        seenReplyHashByWindow[windowKey] = replyHash

        guard let spec = ChatLoopParser.extractLastCommand(from: replyText, defaultCwd: currentDefaultCwd()) else {
            // 收到不含 bridge-cmd 的普通回复，重置连续轮数。
            roundByWindow[windowKey] = 0
            limitLoggedWindows.remove(windowKey)
            emitState(ChatLoopState(phase: .watching, status: L("等待新回复中的命令…"), round: 0, maxRounds: maxRounds, windowTitle: snap.title))
            return
        }

        if currentRound >= maxRounds {
            if limitLoggedWindows.insert(windowKey).inserted {
                emitLog(.warning, L("对话编程 · 已达连续%lld轮上限，暂停自动执行", Int64(maxRounds)))
            }
            emitState(ChatLoopState(phase: .limitReached, status: L("已达连续%lld轮上限，请手动介入", Int64(maxRounds)), round: currentRound, maxRounds: maxRounds, windowTitle: snap.title))
            return
        }

        let nextRound = currentRound + 1
        roundByWindow[windowKey] = nextRound
        emitState(ChatLoopState(phase: .runningCommand, status: L("正在执行第%lld轮命令…", Int64(nextRound)), round: nextRound, maxRounds: maxRounds, windowTitle: snap.title))

        let preview = spec.command.components(separatedBy: "\n").first?.prefix(60) ?? ""
        emitLog(.bridge, L("对话编程 · 第%lld轮执行：%@", Int64(nextRound), String(preview)))

        let exec = runCommand(spec)
        guard isActive() else { return }

        let resultText = ChatLoopParser.formatResult(
            round: nextRound,
            cwd: spec.cwd,
            exitCode: exec.exitCode,
            timedOut: exec.timedOut,
            durationSeconds: exec.duration,
            stdout: exec.stdout,
            stderr: exec.stderr
        )

        let sent = sendBack(text: resultText, expectedTitle: snap.title)
        if sent {
            wasGeneratingByWindow[windowKey] = true
            emitLog(.bridge, L("对话编程 · 第%lld轮完成（退出码%lld），已回传结果", Int64(nextRound), Int64(exec.exitCode)))
            emitState(ChatLoopState(phase: .watching, status: L("已回传第%lld轮结果，等待回复…", Int64(nextRound)), round: nextRound, maxRounds: maxRounds, windowTitle: snap.title))
        } else {
            emitLog(.warning, L("对话编程 · 第%lld轮结果未能自动回传，请检查Gemini窗口", Int64(nextRound)))
            emitState(ChatLoopState(phase: .watching, status: L("结果回传未确认，等待下次回复…"), round: nextRound, maxRounds: maxRounds, windowTitle: snap.title))
        }
    }
}
