import SwiftUI
import Cocoa
import ApplicationServices
import IOKit.pwr_mgt

// MARK: - AX helpers

func axCopy<T>(_ el: AXUIElement, _ attr: String) -> T? {
    var v: AnyObject?
    if AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success { return v as? T }
    return nil
}

func posSize(_ el: AXUIElement) -> (CGPoint, CGSize) {
    var p = CGPoint.zero, s = CGSize.zero
    if let pv: AnyObject = axCopy(el, kAXPositionAttribute) { AXValueGetValue(pv as! AXValue, .cgPoint, &p) }
    if let sv: AnyObject = axCopy(el, kAXSizeAttribute) { AXValueGetValue(sv as! AXValue, .cgSize, &s) }
    return (p, s)
}

func findGemini() -> pid_t? {
    for app in NSWorkspace.shared.runningApplications {
        if app.bundleIdentifier == "com.google.GeminiMacOS" { return app.processIdentifier }
    }
    return nil
}

// MARK: - Watcher core

class ApproverCore {
    var curPid: pid_t = 0
    var app: AXUIElement = AXUIElementCreateApplication(0)
    var pruneFrame = CGRect.zero
    var pruneOn = false
    var onLog: (String) -> Void = { _ in }

    struct ConvItem {
        var el: AXUIElement
        var desc: String
        var name: String
        var status: String
    }

    func reconnect() -> Bool {
        if let pid = findGemini() {
            if pid != curPid {
                curPid = pid
                app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 5)
            }
            return true
        }
        return false
    }

    func mainWindow() -> AXUIElement? {
        guard let wins: [AXUIElement] = axCopy(app, kAXWindowsAttribute), !wins.isEmpty else { return nil }
        return wins[0]
    }

    func parseConv(_ desc: String) -> (String, String)? {
        guard let start = desc.firstIndex(of: "“"), let end = desc.lastIndex(of: "”"), end > start else { return nil }
        let name = String(desc[desc.index(after: start)..<end])
        let after = desc.index(after: end)
        var status = ""
        if after < desc.endIndex {
            status = String(desc[after...]).replacingOccurrences(of: "，", with: "").trimmingCharacters(in: .whitespaces)
        }
        return (name, status)
    }

    func findOutline(_ el: AXUIElement, depth: Int) -> AXUIElement? {
        if depth > 25 { return nil }
        let role: String = axCopy(el, kAXRoleAttribute) ?? ""
        if role == "AXOutline" { return el }
        if role == "AXScrollArea" {
            let (_, s) = posSize(el)
            if s.width > 300 { return nil }
        }
        if role == "AXStaticText" || role == "AXImage" { return nil }
        guard let kids: [AXUIElement] = axCopy(el, kAXChildrenAttribute) else { return nil }
        for c in kids {
            if let f = findOutline(c, depth: depth + 1) { return f }
        }
        return nil
    }

    func scanSidebar(_ win: AXUIElement) -> [ConvItem] {
        guard let outline = findOutline(win, depth: 0) else { return [] }
        var items: [ConvItem] = []
        func walk(_ el: AXUIElement, depth: Int) {
            if depth > 12 { return }
            let role: String = axCopy(el, kAXRoleAttribute) ?? ""
            if role == "AXButton" {
                let d: String = axCopy(el, "AXDescription") ?? ""
                if let (name, status) = parseConv(d) {
                    items.append(ConvItem(el: el, desc: d, name: name, status: status))
                }
                return
            }
            if role == "AXStaticText" || role == "AXImage" { return }
            guard let kids: [AXUIElement] = axCopy(el, kAXChildrenAttribute) else { return }
            for c in kids { walk(c, depth: depth + 1) }
        }
        walk(outline, depth: 0)
        return items
    }

    func needsAttention(_ item: ConvItem) -> Bool {
        let s = item.status
        return s.contains("注意") || s.contains("等待") || s.contains("输入")
    }

    func clickAllows(_ el: AXUIElement, depth: Int) -> Int {
        if depth > 80 { return 0 }
        var n = 0
        let role: String = axCopy(el, kAXRoleAttribute) ?? ""
        if role == "AXStaticText" || role == "AXImage" { return 0 }
        if pruneOn && depth > 0 && role != "AXWindow" && role != "AXButton" {
            let (p, s) = posSize(el)
            let r = CGRect(origin: p, size: s)
            if s.width <= 0 || s.height <= 0 || !r.intersects(pruneFrame) { return 0 }
        }
        if role == "AXButton" {
            let d: String = axCopy(el, "AXDescription") ?? ""
            if (d.contains("允许") || d.localizedCaseInsensitiveContains("allow")) &&
               (d.contains("快捷键") || d == "允许" || d.lowercased() == "allow") {
                let (p, s) = posSize(el)
                AXUIElementPerformAction(el, kAXPressAction as CFString)
                onLog("点击允许 [\(Int(p.x)),\(Int(p.y))] \(d)")
                return 1
            }
            return 0
        }
        guard let kids: [AXUIElement] = axCopy(el, kAXChildrenAttribute) else { return 0 }
        for c in kids { n += clickAllows(c, depth: depth + 1) }
        return n
    }

    /// one polling cycle; returns status string for UI
    func cycle() -> String {
        if !reconnect() { return "Gemini 未运行" }
        var status = "监视中"
        autoreleasepool {
            guard let win = mainWindow() else { status = "无窗口"; return }
            let winTitle: String = axCopy(win, kAXTitleAttribute) ?? ""
            let items = scanSidebar(win)
            let needy = items.filter { needsAttention($0) }
            if needy.isEmpty {
                let (wp, ws) = posSize(win)
                pruneFrame = CGRect(origin: wp, size: ws)
                pruneOn = true
                let n = clickAllows(win, depth: 0)
                pruneOn = false
                if n > 0 {
                    onLog("前台对话点击 \(n) 个允许")
                    status = "已批准 \(n) 个"
                }
            } else {
                let origName = winTitle.replacingOccurrences(of: "Gemini - ", with: "")
                var switched = false
                for item in needy {
                    let isActive = winTitle.contains(item.name)
                    if !isActive {
                        onLog("切换到「\(item.name)」(\(item.status))")
                        AXUIElementPerformAction(item.el, kAXPressAction as CFString)
                        Thread.sleep(forTimeInterval: 1.5)
                        switched = true
                    }
                    for _ in 0..<3 {
                        guard let w2 = mainWindow() else { break }
                        pruneOn = false
                        let n = clickAllows(w2, depth: 0)
                        if n == 0 { break }
                        onLog("「\(item.name)」批准 \(n) 个")
                        status = "已批准·\(item.name)"
                        Thread.sleep(forTimeInterval: 1.0)
                    }
                }
                if switched {
                    if let origItem = scanSidebar(win).first(where: { origName.contains($0.name) || $0.name == origName }) {
                        onLog("切回「\(origItem.name)」")
                        AXUIElementPerformAction(origItem.el, kAXPressAction as CFString)
                    }
                }
            }
        }
        return status
    }
}

// MARK: - UI state

class AppState: ObservableObject {
    @Published var running = false
    @Published var trusted = false
    @Published var statusLine = "已暂停"
    @Published var logText = ""
    @Published var clickCount = 0

    let core = ApproverCore()
    var thread: Thread?
    let logPath = NSHomeDirectory() + "/gemini-approver/app.log"
    @Published var preventDisplaySleep = true
    var powerAssertion: IOPMAssertionID = 0
    var powerAssertionOn = false

    func setDisplaySleepPrevention(_ on: Bool) {
        if on && !powerAssertionOn {
            var id = IOPMAssertionID(0)
            let ok = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Gemini批准助手监视中，防止锁屏后无法自动批准" as CFString,
                &id)
            if ok == kIOReturnSuccess {
                powerAssertion = id
                powerAssertionOn = true
                appendLog("已开启防止屏幕睡眠（监视期间不会自动锁屏）")
            }
        } else if !on && powerAssertionOn {
            IOPMAssertionRelease(powerAssertion)
            powerAssertionOn = false
            appendLog("已恢复屏幕睡眠/锁屏")
        }
    }

    init() {
        core.onLog = { [weak self] msg in
            self?.appendLog(msg)
            if msg.contains("批准") || msg.contains("点击允许") {
                DispatchQueue.main.async { self?.clickCount += 1 }
            }
        }
    }

    func ts() -> String {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss"
        return f.string(from: Date())
    }

    func appendLog(_ msg: String) {
        let line = "[\(ts())] \(msg)"
        DispatchQueue.main.async {
            self.logText = line + "\n" + self.logText
            if self.logText.count > 20000 {
                self.logText = String(self.logText.prefix(20000))
            }
        }
        if let data = (line + "\n").data(using: .utf8) {
            if let h = FileHandle(forWritingAtPath: logPath) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: URL(fileURLWithPath: logPath))
            }
        }
    }

    func start() {
        guard !running else { return }
        running = true
        statusLine = "监视中"
        appendLog("开始监视")
        setDisplaySleepPrevention(preventDisplaySleep)
        if thread == nil || !thread!.isExecuting {
            thread = Thread { [weak self] in
                guard let self = self else { return }
                while !Thread.current.isCancelled {
                    if self.running && AXIsProcessTrusted() {
                        let s = self.core.cycle()
                        DispatchQueue.main.async {
                            if self.running { self.statusLine = s }
                        }
                    }
                    Thread.sleep(forTimeInterval: 1.5)
                }
            }
            thread?.stackSize = 1 << 20
            thread?.start()
        }
    }

    func pause() {
        running = false
        statusLine = "已暂停"
        appendLog("暂停监视")
        setDisplaySleepPrevention(false)
    }

    func refreshTrust() {
        trusted = AXIsProcessTrusted()
    }
}

// MARK: - SwiftUI views

struct ContentView: View {
    @ObservedObject var state: AppState
    let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 14) {
            if !state.trusted {
                VStack(spacing: 8) {
                    Text("需要辅助功能权限").font(.headline)
                    Text("点击下方按钮授权后，回到本窗口即可").font(.caption).foregroundColor(.secondary)
                    Button("打开授权设置") {
                        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(opts)
                    }
                }
                .padding(8)
                .background(Color.orange.opacity(0.15))
                .cornerRadius(8)
            }

            HStack {
                Circle()
                    .fill(state.running ? Color.green : Color.gray)
                    .frame(width: 12, height: 12)
                Text(state.statusLine).font(.headline)
                Spacer()
                Text("已批准 \(state.clickCount) 次").foregroundColor(.secondary)
            }

            Toggle("监视时阻止屏幕自动锁屏", isOn: Binding(
                get: { state.preventDisplaySleep },
                set: { v in
                    state.preventDisplaySleep = v
                    if state.running { state.setDisplaySleepPrevention(v) }
                }))
                .font(.caption)
                .toggleStyle(.checkbox)

            Button(action: {
                if state.running { state.pause() } else { state.start() }
            }) {
                Text(state.running ? "暂停" : "开始")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(state.running ? .red : .green)
            .disabled(!state.trusted)
            .keyboardShortcut(.return, modifiers: [])

            ScrollView {
                Text(state.logText.isEmpty ? "暂无日志" : state.logText)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .background(Color.black.opacity(0.05))
            .cornerRadius(6)
        }
        .padding(16)
        .frame(width: 420, height: 400)
        .onReceive(timer) { _ in state.refreshTrust() }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct GeminiApproverApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView(state: state)
        }
        .windowResizability(.contentSize)
    }
}
