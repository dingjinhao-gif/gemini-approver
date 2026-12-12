import AppKit
import Combine
import IOKit.pwr_mgt
@preconcurrency import ApplicationServices

struct LogEntry: Identifiable {
    let id = UUID()
    let date: Date
    let kind: LogKind
    let message: String
}

enum AppSheet: String, Identifiable {
    case preferences, startBridge, tasks, guide
    var id: String { rawValue }
}

func appVersionString() -> String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
}

// 辅助功能树只能在这条串行队列上访问。取消信号可以从主线程安全地打断等待。
private final class ApprovalWorker: @unchecked Sendable {
    typealias Result = (status: String, connected: Bool, phase: ApprovalPhase)
    let queue = DispatchQueue(label: "GeminiApprover.approval", qos: .utility)
    let control: ApprovalRunControl
    let locks: URL?
    let check: @Sendable () -> Bool
    let cycle: (ApprovalRunControl.Snapshot) -> Result
    let metrics: () -> ApprovalMetrics?

    init(owner: AppState, control: ApprovalRunControl, locks: URL?, trusted: @escaping @Sendable () -> Bool,
         simulate: ((ApprovalRunControl.Snapshot) -> Result)?) {
        self.control = control
        self.locks = locks
        check = trusted
        if let simulate { cycle = simulate; metrics = { nil }; return }
        let core = ApproverCore(accessibility: GeminiAccessibility(), control: control, isTrusted: trusted)
        core.onApprove = { [weak owner] count in
            DispatchQueue.main.async { owner?.clickCount += count }
        }
        core.onLog = { [weak owner] kind, text, detail in
            DispatchQueue.main.async { owner?.appendLog(kind, text, fileMessage: detail) }
        }
        cycle = core.cycle
        metrics = { core.metrics }
    }

    func tick(owner: AppState) {
        guard let session = control.snapshot() else { return }
        let result: Result
        let sample: ApprovalMetrics?
        if !check() {
            sample = nil
            result = ("辅助功能权限已撤销", false, .permissionRequired)
        } else {
            do {
                result = try ProcessLease.withLease(.desktop, directory: locks) {
                    autoreleasepool { cycle(session) }
                }
                sample = metrics()
            } catch {
                sample = nil
                result = (error.localizedDescription, false, .limited)
            }
        }
        DispatchQueue.main.async { [weak owner] in
            guard self.control.isCurrent(session) else { return }
            owner?.receive(result, sample: sample)
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    typealias Scan = @Sendable (ApprovalRunControl.Snapshot) -> (status: String, connected: Bool, phase: ApprovalPhase)
    private let preferences: UserDefaults
    private let permission: @Sendable () -> Bool
    private let clock: () -> Date
    private let lockDirectory: URL?
    private let scan: Scan?
    private let control: ApprovalRunControl
    private lazy var worker = ApprovalWorker(owner: self, control: control, locks: lockDirectory,
                                             trusted: permission, simulate: scan)
    private var timer: DispatchSourceTimer?
    private var assertion: IOPMAssertionID = 0
    private var launched = false
    private var inspection = 0
    private let fileLog: FileLog
    private let logQueue = DispatchQueue(label: "GeminiApprover.log", qos: .utility)
    let bridge: BridgeWatcher
    let bridgeRoot: URL
    let guide: String?
    @Published private(set) var running = false
    @Published private(set) var trusted: Bool
    @Published private(set) var phase: ApprovalPhase = .paused
    @Published private(set) var detail = ""
    @Published private(set) var lastScan: Date?
    @Published private(set) var metrics: ApprovalMetrics?
    @Published private(set) var powerOn = false
    @Published private(set) var powerFailed = false
    @Published private(set) var logEntries: [LogEntry] = []
    @Published private(set) var relay = BridgeWatcher.State()
    @Published private(set) var pendingReview: [String]?
    @Published private(set) var inspecting = false
    @Published private(set) var relayRequested = false
    @Published private(set) var closing = false
    @Published private(set) var notice: String?
    @Published var sheet: AppSheet?
    @Published var clickCount = 0
    @Published var previewOnly: Bool {
        didSet {
            preferences.set(previewOnly, forKey: "previewOnly")
            control.setPreviewOnly(previewOnly)
            if running { pause() }
        }
    }
    @Published var autoSwitchBackground: Bool {
        didSet {
            control.setAutoSwitchBackground(autoSwitchBackground)
            preferences.set(autoSwitchBackground, forKey: "autoSwitchBackground")
        }
    }
    @Published var preventDisplaySleep: Bool {
        didSet {
            preferences.set(preventDisplaySleep, forKey: "preventDisplaySleep")
            updatePower()
        }
    }
    @Published var showInDock: Bool {
        didSet {
            preferences.set(showInDock, forKey: "showInDock")
            NSApp?.setActivationPolicy(showInDock ? .regular : .accessory)
        }
    }
    @Published private(set) var startAtLaunch: Bool
    @Published var retentionDays: Int {
        didSet {
            preferences.set(retentionDays, forKey: "retentionDays")
            bridge.setRetentionDays(retentionDays)
            logQueue.async { [fileLog, retentionDays] in fileLog.setRetentionDays(retentionDays) }
        }
    }
    private let fileTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    init(defaults: UserDefaults = .standard, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         trusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() }, now: @escaping () -> Date = Date.init,
         locks: URL? = nil, scan: Scan? = nil, scanInterval: TimeInterval = 1.5, protocolURL: URL? = nil) {
        preferences = defaults
        permission = trusted
        clock = now
        lockDirectory = locks
        self.scan = scan
        self.trusted = trusted()
        let background = defaults.bool(forKey: "autoSwitchBackground")
        let preview = defaults.bool(forKey: "previewOnly")
        autoSwitchBackground = background
        previewOnly = preview
        preventDisplaySleep = defaults.bool(forKey: "preventDisplaySleep")
        showInDock = defaults.object(forKey: "showInDock") as? Bool ?? true
        startAtLaunch = defaults.bool(forKey: "relayOptInV2")
        let savedDays = defaults.object(forKey: "retentionDays") as? Int ?? 30
        let days = [0, 7, 30, 90].contains(savedDays) ? savedDays : 30
        retentionDays = days
        control = ApprovalRunControl(autoSwitchBackground: background, previewOnly: preview)
        bridgeRoot = home.appendingPathComponent("gemini-bridge", isDirectory: true)
        bridge = BridgeWatcher(root: bridgeRoot, scanInterval: scanInterval)
        fileLog = FileLog(url: home.appendingPathComponent("gemini-approver/app.log"))
        let url = protocolURL ?? Bundle.main.url(forResource: "BRIDGE", withExtension: "md")
        guide = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        fileLog.setRetentionDays(days)
        bridge.setRetentionDays(days)
        bridge.setLogger { [weak self] kind, message in
            DispatchQueue.main.async { self?.appendLog(kind == .warning ? .warning : .bridge, message) }
        }
        bridge.setStateHandler { [weak self] state in self?.relay = state }
    }

    func launch() {
        guard !launched else { return }
        launched = true
        if startAtLaunch { inspect(automatic: true) }
        else { bridge.refresh() }
    }

    var approvalTitle: String {
        guard trusted else { return "需要辅助功能权限" }
        switch phase {
        case .paused: return "已暂停"
        case .permissionRequired: return "需要辅助功能权限"
        case .waitingForApp: return "等待Gemini启动"
        case .waitingForWindow: return "等待Gemini窗口"
        case .monitoring: return "正在监视"
        case .preview: return "正在预览"
        case .limited: return running ? "部分功能受限" : "暂时无法开始"
        case .unconfirmed: return "等待确认"
        }
    }

    var approvalDetail: String {
        if !trusted { return "在系统设置的“隐私与安全性”中允许辅助功能访问。" }
        if !detail.isEmpty { return detail }
        if previewOnly { return "只显示匹配结果，不点击按钮或切换对话。" }
        if autoSwitchBackground { return "空闲时会短暂切换对话，处理后尝试切回。" }
        return "只在当前对话中自动点击“允许”。"
    }

    var scope: String { previewOnly ? "仅预览" : autoSwitchBackground ? "包含后台对话" : "当前对话" }
    var actionTitle: String {
        if !trusted { return "请求授权" }
        if running { return previewOnly ? "停止预览" : "暂停审批" }
        return previewOnly ? "开始预览" : "开始审批"
    }

    var relayTitle: String {
        if inspecting { return "正在检查" }
        if pendingReview != nil { return "等待确认" }
        if !relayRequested && !relay.runningIDs.isEmpty { return "已停止接收" }
        if relayRequested && relay.phase == .off { return "正在开启" }
        switch relay.phase {
        case .off: return "已关闭"
        case .waitingForLock: return "等待其他实例退出"
        case .listening: return "接收中"
        case .draining: return "正在收尾"
        case .blocked: return "需要处理"
        case .stopping: return "正在停止"
        }
    }

    var taskSummary: String {
        let queueCount = pendingReview?.count ?? relay.queuedIDs.count
        var text = "\(relay.runningIDs.count)项运行中 · \(queueCount)项排队"
        if relay.pendingCount > 0 { text += " · \(relay.pendingCount)项待投递" }
        return text
    }

    var hasActivity: Bool { running || relayRequested || !relay.runningIDs.isEmpty || inspecting || pendingReview != nil }
    var statusSummary: String { "审批\(approvalTitle) · 中继\(relayTitle) · \(taskSummary)" }

    func refreshPermission() {
        let granted = permission()
        if granted != trusted {
            trusted = granted
            if granted { appendLog(.system, "已授予辅助功能权限") }
        }
        if !granted && running {
            pause()
            appendLog(.warning, "辅助功能权限已撤销，审批已暂停")
        }
    }

    func requestPermission() {
        // Apple公开的提示选项值。避免在Swift 6下读取可变的全局CFString指针。
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func toggleApproval() {
        if running { pause() }
        else if !trusted { requestPermission() }
        else { start() }
    }

    func start() {
        refreshPermission()
        guard trusted, !running, !closing else { return }
        do {
            let lease = try ProcessLease.acquire(.approval, directory: lockDirectory)
            control.setRunning(true)
            running = true
            phase = .waitingForWindow
            detail = "正在检查Gemini窗口…"
            lastScan = nil
            updatePower()
            appendLog(.system, previewOnly ? "开始预览，仅检查当前对话" : "开始自动审批 · \(scope)")
            let worker = self.worker
            let timer = DispatchSource.makeTimerSource(queue: worker.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(1500), leeway: .milliseconds(100))
            timer.setEventHandler { @Sendable [weak self] in
                guard let self else { return }
                withExtendedLifetime(lease) { worker.tick(owner: self) }
            }
            self.timer = timer
            timer.resume()
        } catch {
            phase = .limited
            detail = error.localizedDescription
            appendLog(.warning, detail)
        }
    }

    fileprivate func receive(_ result: ApprovalWorker.Result, sample: ApprovalMetrics?) {
        if result.phase == .permissionRequired { refreshPermission(); return }
        if let sample, sample != metrics { metrics = sample }
        lastScan = clock()
        phase = result.phase
        detail = result.status
    }

    func pause() {
        guard running else { return }
        control.setRunning(false)
        timer?.cancel()
        timer = nil
        running = false
        phase = .paused
        detail = ""
        updatePower()
        appendLog(.system, "已暂停\(previewOnly ? "预览" : "自动审批")")
    }

    private func updatePower() {
        powerFailed = false
        if running && preventDisplaySleep && !powerOn {
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "GeminiApprover监视期间保持屏幕唤醒" as CFString, &assertion)
            powerOn = result == kIOReturnSuccess
            powerFailed = !powerOn
            if powerFailed { appendLog(.warning, "未能保持屏幕唤醒，请检查电源设置") }
        } else if powerOn && (!running || !preventDisplaySleep) {
            IOPMAssertionRelease(assertion)
            powerOn = false
        }
    }

    func inspect(automatic: Bool = false) {
        guard !closing && !relayRequested else { return }
        inspection += 1
        let token = inspection
        inspecting = true
        pendingReview = nil
        if !automatic { sheet = .startBridge }
        bridge.inspectQueue { [weak self] result in
            guard let self, self.inspection == token, !self.closing else { return }
            self.inspecting = false
            switch result {
            case .success(let ids):
                self.pendingReview = ids
                if automatic && self.startAtLaunch && ids.isEmpty {
                    self.enableRelay(including: [], onLaunch: true)
                } else if automatic {
                    self.appendLog(.warning, "上次有\(ids.count)项排队，中继等待确认")
                }
            case .failure(let error):
                self.appendLog(.warning, "无法检查收件箱 · \(error.localizedDescription)")
                self.showNotice("检查失败 · \(error.localizedDescription)")
            }
        }
    }

    func cancelReview() {
        inspection += 1
        pendingReview = nil
        inspecting = false
        if !relayRequested { setLaunchPreference(false) }
    }

    func setLaunchPreference(_ value: Bool) {
        startAtLaunch = value
        preferences.set(value, forKey: "relayOptInV2")
    }

    func enableRelay(including ids: Set<String>, onLaunch: Bool) {
        guard let reviewed = pendingReview, ids.isSubset(of: Set(reviewed)),
              !closing, !inspecting, !relayRequested else { return }
        pendingReview = nil
        relayRequested = true
        setLaunchPreference(onLaunch)
        bridge.start(approvedQueuedIDs: ids)
        if sheet == .startBridge { sheet = nil }
    }

    func stopRelay(interrupt: Bool = false) {
        setLaunchPreference(false)
        relayRequested = false
        cancelReview()
        if interrupt { bridge.interruptAll() } else { bridge.stop() }
        appendLog(.system, interrupt ? "已请求中断运行中的命令" : "中继已停止接收新命令")
    }

    func stopAll() {
        pause()
        stopRelay()
        if !relay.runningIDs.isEmpty { sheet = .tasks }
        else { sheet = nil }
    }

    func shutdown(interrupt: Bool, completion: @escaping @MainActor @Sendable () -> Void) {
        guard !closing else { return }
        closing = true
        inspection += 1
        pause()
        bridge.shutdownAsync(interrupt: interrupt) { [logQueue] in
            logQueue.async { DispatchQueue.main.async(execute: completion) }
        }
    }

    func appendLog(_ kind: LogKind, _ text: String, fileMessage: String? = nil) {
        let date = clock()
        if !text.isEmpty {
            logEntries.insert(LogEntry(date: date, kind: kind, message: text), at: 0)
            if logEntries.count > 200 { logEntries.removeLast(logEntries.count - 200) }
        }
        let disk = fileMessage ?? text
        guard !disk.isEmpty else { return }
        let line = "[\(fileTime.string(from: date))] \(disk)\n"
        logQueue.async { [weak self, fileLog] in
            do { try fileLog.append(line) }
            catch {
                DispatchQueue.main.async { [weak self] in self?.showNotice("无法写入日志 · \(error.localizedDescription)") }
            }
        }
    }

    func clearList() { logEntries.removeAll() }

    func clearHistory() {
        bridge.clearHistory { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result {
                self.showNotice("清理未完成 · \(error.localizedDescription)")
                return
            }
            self.logQueue.async { [weak self, fileLog = self.fileLog] in
                let cleared = Result { try fileLog.clear() }
                DispatchQueue.main.async { [weak self] in
                    switch cleared {
                    case .success:
                        self?.clearList()
                        self?.showNotice("已清理本地日志和已完成任务的内容")
                    case .failure(let error): self?.showNotice("清理未完成 · \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func openLog() {
        logQueue.async { [weak self, fileLog] in
            let result = Result { try fileLog.prepare() }
            DispatchQueue.main.async { [weak self] in
                do {
                    try result.get()
                    if !NSWorkspace.shared.open(fileLog.url) { self?.showNotice("请在访达打开\(fileLog.url.path)") }
                } catch { self?.showNotice("无法打开日志 · \(error.localizedDescription)") }
            }
        }
    }

    func copyGuide() {
        guard let guide else { showNotice("安装包缺少BRIDGE.md"); return }
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(guide, forType: .string)
        showNotice(ok ? "中继协议已复制" : "写入剪贴板失败")
    }

    func showNotice(_ message: String) {
        notice = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.notice == message { self?.notice = nil }
        }
    }
}
