import AppKit
import SwiftUI

private final class Permission: @unchecked Sendable {
    private let lock = NSLock()
    private var granted = false
    func set(_ value: Bool) { lock.lock(); granted = value; lock.unlock() }
    func read() -> Bool { lock.lock(); defer { lock.unlock() }; return granted }
}

@main
@MainActor
struct AppStateTests {
    static func wait(_ condition: () -> Bool, _ message: String, timeout: TimeInterval = 5) {
        let limit = Date(timeIntervalSinceNow: timeout)
        while !condition() && Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        precondition(condition(), message)
    }

    static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("GeminiState-" + UUID().uuidString)
        let name = "GeminiState." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let locks = base.appendingPathComponent("locks")
        let root = base.appendingPathComponent("gemini-bridge")
        let inbox = root.appendingPathComponent("inbox")
        let guide = URL(fileURLWithPath: AppLanguage.isEnglish ? "BRIDGE.en.md" : "BRIDGE.md")
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let permission = Permission()
        func makeState() -> AppState {
            AppState(defaults: defaults, home: base, trusted: { permission.read() }, locks: locks,
                     scan: { $0.previewOnly ? (L("当前对话匹配「%@」", "Allow"), true, .preview) :
                        (L("等待Gemini窗口"), true, .waitingForWindow) }, scanInterval: 0.05)
        }
        func submit(_ id: String, _ command: String = "printf ok") throws {
            let body = try JSONSerialization.data(withJSONObject: ["cmd": command, "cwd": base.path])
            try body.write(to: inbox.appendingPathComponent(id + ".request.json"), options: .atomic)
        }
        func result(_ id: String) -> String? {
            let path = root.appendingPathComponent("outbox/\(id).result.json")
            guard let data = try? Data(contentsOf: path),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return json["status"] as? String
        }
        func shutdown(_ state: AppState) {
            var finished = false
            state.shutdown(interrupt: true) { finished = true }
            wait({ finished && !state.pausing }, "退出未完成")
        }

        if CommandLine.arguments.count == 2 {
            let output = URL(fileURLWithPath: CommandLine.arguments[1])
            try fm.createDirectory(at: output, withIntermediateDirectories: true)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            app.applicationIconImage = NSImage(contentsOfFile: "app-src/AppIcon.icns")
            app.finishLaunching()
            let state = makeState()
            state.launch()
            try capture(state, output)
            shutdown(state)
            permission.set(true)
            let preview = makeState()
            preview.launch()
            preview.previewOnly = true
            preview.start()
            wait({ preview.phase == .preview }, "模拟预览未启动")
            preview.appendLog(.preview, L("仅预览 · %@ · %@", "API docs", preview.detail), fileMessage: "")
            try capture(preview, output)
            preview.pause()
            preview.previewOnly = false
            shutdown(preview)
            let ready = AppState(defaults: defaults, home: base, trusted: { true }, locks: locks,
                                 scan: { _ in (L("只处理当前对话"), true, .monitoring) })
            ready.launch()
            ready.appendLog(.system, L("已授予辅助功能权限"))
            ready.start()
            wait({ ready.phase == .monitoring }, "模拟监视未启动")
            ready.appendLog(.foreground, L("当前对话 · 已点击「%@」", AppLanguage.isEnglish ? "Allow" : "允许"))
            ready.clickCount = 1
            try capture(ready, output)
            shutdown(ready)
            return
        }

        try submit("old")
        let state = makeState()
        precondition(state.approvalTitle == (AppLanguage.isEnglish ? "Accessibility required" : "需要辅助功能权限"))
        precondition(state.guide != nil && state.guide == (try? String(contentsOf: guide, encoding: .utf8)))
        state.launch()
        precondition(state.approvalTitle == L("需要辅助功能权限") && state.actionTitle == L("请求授权"))
        state.start()
        wait({ state.relay.queuedIDs == ["old"] }, "首次启动未显示旧请求")
        precondition(!state.running && !state.relay.enabled && !state.autoSwitchBackground && !state.preventDisplaySleep)
        precondition(result("old") == nil && !fm.fileExists(atPath: root.appendingPathComponent("done").path))
        permission.set(true)
        state.refreshPermission()
        precondition(state.approvalTitle == L("已暂停") && state.actionTitle == L("开始审批"))
        state.start()
        wait({ state.phase == .waitingForWindow && state.lastScan != nil }, "无窗口时错误显示就绪")
        precondition(state.approvalTitle == L("等待Gemini窗口") && state.phase == .waitingForWindow)
        precondition(state.actionTitle == L("暂停审批"))
        let other = makeState()
        other.start()
        precondition(!other.running && other.phase == .limited)
        shutdown(other)
        state.pause()
        state.previewOnly = true
        wait({ !state.pausing }, "暂停未完成")
        precondition((try? ProcessLease.acquire(.approval, directory: locks)) != nil, "完成暂停时仍持有锁")
        state.start()
        wait({ state.phase == .preview }, "预览状态错误")
        permission.set(false)
        state.refreshPermission()
        precondition(!state.running && !state.powerOn)
        state.inspect()
        wait({ state.pendingReview == ["old"] }, "旧任务未列出")
        precondition(!state.canOpenSheet && !state.canToggleRelay && state.hasActivity)
        precondition(state.relayTitle == (AppLanguage.isEnglish ? "Review pending requests" : "请审阅积压命令"))
        state.enableRelay(including: [], onLaunch: true)
        wait({ result("old") == "skipped" }, "旧任务没有按要求跳过")
        try submit("ordinary")
        wait({ result("ordinary") == "success" }, "无法处理新命令")
        state.stopAll()
        wait({ state.relay.phase == .off }, "未关闭中继")
        precondition(!state.startAtLaunch)
        state.clearList()
        precondition(state.logEntries.isEmpty && fm.fileExists(atPath: base.appendingPathComponent("gemini-approver/app.log").path))
        shutdown(state)

        // 模拟系统辅助功能调用尚未返回时快速暂停、再开始。不得排队补点或误报其他实例。
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let delayed = AppState(defaults: defaults, home: base, trusted: { true }, locks: locks,
                               scan: { _ in
                                   entered.signal()
                                   precondition(resume.wait(timeout: .now() + 5) == .success)
                                   return (L("只处理当前对话"), true, .monitoring)
                               })
        delayed.previewOnly = false
        delayed.start()
        precondition(entered.wait(timeout: .now() + 5) == .success)
        delayed.pause()
        delayed.start()
        precondition(delayed.pausing && delayed.actionTitle == L("正在暂停") && delayed.phase == .paused)
        resume.signal()
        wait({ !delayed.pausing }, "旧检查完成后仍无法开始")
        precondition(!delayed.running && delayed.lastScan == nil && delayed.phase == .paused)
        resume.signal()
        delayed.start()
        wait({ delayed.phase == .monitoring }, "重新开始时与自身冲突")
        shutdown(delayed)

        for (phase, expected) in [(ApprovalPhase.waitingForApp, L("等待Gemini启动")), (.monitoring, L("正在监视"))] {
            let demo = AppState(defaults: defaults, home: base, trusted: { true }, locks: locks,
                                scan: { _ in (expected, phase == .monitoring, phase) })
            demo.previewOnly = false
            demo.start()
            wait({ demo.lastScan != nil }, "没有收到检查结果")
            precondition(demo.approvalTitle == expected && demo.actionTitle == L("暂停审批"))
            demo.pause()
            demo.previewOnly = true
            shutdown(demo)
        }
        try submit("queued")
        let second = makeState()
        second.launch()
        wait({ second.relay.queuedIDs.contains("queued") }, "重启后未保留排队请求")
        precondition(!second.relayRequested && second.previewOnly && result("queued") == nil)
        second.inspect()
        wait({ second.pendingReview == ["queued"] }, "新队列未载入")
        second.enableRelay(including: ["queued"], onLaunch: true)
        wait({ result("queued") == "success" }, "授权执行的旧任务未完成")
        shutdown(second)

        try submit("on-restart")
        let cancelled = makeState()
        cancelled.launch()
        wait({ cancelled.pendingReview == ["on-restart"] }, "随App启动未等待用户确认旧任务")
        cancelled.inspect()
        wait({ cancelled.pendingReview == ["on-restart"] }, "未打开旧任务审阅")
        cancelled.cancelReview()
        cancelled.sheet = nil
        cancelled.enableRelay(including: ["on-restart"], onLaunch: false)
        precondition(cancelled.startAtLaunch && !cancelled.relayRequested && cancelled.pendingReview == nil)
        precondition(cancelled.canOpenSheet && cancelled.canToggleRelay && result("on-restart") == nil)
        shutdown(cancelled)
        let third = makeState()
        third.launch()
        wait({ third.pendingReview == ["on-restart"] }, "取消审阅改变了下次启动接收选项")
        precondition(!third.relayRequested && result("on-restart") == nil)
        try submit("next")
        third.inspect()
        wait({ third.pendingReview?.count == 2 }, "审阅列表未更新")
        third.enableRelay(including: ["next"], onLaunch: true)
        wait({ result("next") == "success" && result("on-restart") == "skipped" }, "没有按选择分别处理两个请求")
        shutdown(third)
        let fourth = makeState()
        fourth.launch()
        wait({ fourth.relay.phase == .listening }, "空队列启动时未恢复接收")
        try submit("finish", "sleep 0.25; printf done")
        wait({ fourth.relay.runningIDs.contains("finish") }, "界面未报告运行中的命令")
        fourth.sheet = .preferences
        precondition(!fourth.canOpenSheet && fourth.canToggleRelay && fourth.hasActivity)
        fourth.stopAll()
        precondition(fourth.sheet == .tasks && !fourth.relayRequested && !fourth.startAtLaunch)
        wait({ result("finish") == "success" && fourth.relay.phase == .off }, "停收中断了运行中的命令")
        fourth.clearHistory()
        wait({ fourth.notice == L("已清理本地日志和已完成任务的内容") }, "清理未完成")
        precondition(result("finish") == nil && !fm.fileExists(atPath: base.appendingPathComponent("gemini-approver/app.log").path))
        shutdown(fourth)

        // ChatLoopParser 单元测试
        let reply = """
        先看目录：
        ```bridge-cmd
        echo old
        ```
        再执行真正命令：
        ```bridge-cmd
        # cwd: ~/gemini-approver
        # timeout: 45
        git status -sb
        ```
        """
        let parsed = ChatLoopParser.extractLastCommand(from: reply, defaultCwd: "/tmp")
        precondition(parsed != nil, "未能提取 bridge-cmd")
        precondition(parsed!.command == "git status -sb", "提取命令不匹配")
        precondition(parsed!.cwd.hasSuffix("/gemini-approver"), "cwd 未展开")
        precondition(parsed!.timeout == 45, "timeout 未解析")
        precondition(ChatLoopParser.extractLastCommand(from: "普通回复，没有命令", defaultCwd: "/tmp") == nil, "普通回复误匹配")
        let longOut = String(repeating: "A", count: 5000) + String(repeating: "B", count: 5000)
        let truncated = ChatLoopParser.truncateOutput(longOut, maxChars: 1000)
        precondition(truncated.contains("truncated") && truncated.hasPrefix("AAA") && truncated.hasSuffix("BBB"), "长输出截断异常")
        let formatted = ChatLoopParser.formatResult(round: 2, cwd: "/tmp", exitCode: 0, timedOut: false, durationSeconds: 1.25, stdout: "ok", stderr: "")
        precondition(formatted.contains("[bridge-result round=2 exit=0 duration=1.2s cwd=/tmp]") && formatted.contains("STDOUT:"), "结果格式化异常")
        precondition(ChatLoopParser.promptText(defaultCwd: "/tmp").contains("/tmp"), "开局提示词未包含默认目录")
        print("应用首次启动、互斥、窗口状态、预览、撤权、队列审阅、重启及对话模式编程测试通过")
    }

    static func capture(_ state: AppState, _ dir: URL) throws {
        func save(_ win: NSWindow, _ name: String, dark: Bool = false) throws {
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            win.setFrameOrigin(NSPoint(x: -25000, y: -25000))
            win.orderBack(nil)
            let view = win.contentView!
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.38))
            win.display()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            print(name, view.bounds.size)
            try bitmap.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png"))
            win.orderOut(nil)
        }
        let host = NSHostingController(rootView: ContentView(state: state).environment(\.controlActiveState, .key))
        let win = NSWindow(contentViewController: host)
        win.setContentSize(NSSize(width: 610, height: 650))
        if !state.trusted {
            try save(win, "permission-guide")
            win.setContentSize(NSSize(width: 530, height: 585))
            try save(win, "minimum")
            return
        }
        if state.previewOnly {
            try save(win, "preview")
            return
        }
        try save(win, "main-light")
        try save(win, "main-dark", dark: true)
        let menu = NSHostingController(rootView: MenuBarPopoverView(state: state, open: { _ in }, quit: {}, resize: {}))
        let panel = MenuBarPanel(hosting: menu)
        panel.setContentSize(menu.view.fittingSize)
        try save(panel, "menubar-popover")
        state.pause()
        let inbox = state.bridgeRoot.appendingPathComponent("inbox")
        for name in ["format-docs", "check-build"] {
            try Data(#"{"cmd":"printf example"}"#.utf8).write(to: inbox.appendingPathComponent(name + ".request.json"))
        }
        state.inspect(automatic: true)
        wait({ state.pendingReview != nil }, "未完成队列检查")
        for page in [AppSheet.preferences, .startBridge, .tasks, .guide] {
            let controller = NSHostingController(rootView: DetailsSheet(state: state, page: page))
            let sheet = NSWindow(contentViewController: controller)
            try save(sheet, page.rawValue)
        }
    }
}
