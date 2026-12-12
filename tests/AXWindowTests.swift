import ApplicationServices
import Cocoa

// 可选实机检查。只向本测试创建的子进程发送AXPress，不连接Gemini。
@main @MainActor struct AXWindowTests {
    // 这些字符串模拟Gemini提供的AX属性，独立于测试进程和应用的显示语言。
    enum Fixture: String, CaseIterable {
        case chinese, english
        var title: String { self == .chinese ? "Gemini - 本机测试窗口" : "Gemini - Local test window" }
        var button: String { self == .chinese ? "允许" : "Allow" }
        var description: String {
            self == .chinese ? "允许，键盘快捷键为 Command Return" : "Allow, Keyboard shortcut Command Return"
        }
    }

    final class Counter: NSObject {
        @objc func pressed(_ sender: NSButton) {
            let target = URL(fileURLWithPath: CommandLine.arguments[2])
            let count = (try? String(contentsOf: target, encoding: .utf8)).flatMap(Int.init) ?? 0
            do { try Data(String(count + 1).utf8).write(to: target, options: .atomic) } catch { exit(1) }
        }
    }
    static func main() {
        do { try testWindow() } catch {
            print(L("原生窗口检查失败 · %@", error.localizedDescription))
            exit(1)
        }
    }

    static func testWindow() throws {
        if CommandLine.arguments.dropFirst().first == "--only-test-window" {
            guard CommandLine.arguments.count == 4, let fixture = Fixture(rawValue: CommandLine.arguments[3]) else {
                exit(1)
            }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            let w = NSWindow(
                contentRect: NSRect(x: 140, y: 180, width: 354, height: 106), styleMask: [.titled],
                backing: .buffered, defer: false)
            w.title = fixture.title
            let obj = Counter()
            let button = NSButton(title: fixture.button, target: obj, action: #selector(Counter.pressed(_:)))
            button.setAccessibilityLabel(fixture.description)
            button.frame = NSRect(x: 85, y: 30, width: 180, height: 40)
            w.contentView!.addSubview(button)
            w.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 18) { exit(1) }
            withExtendedLifetime([obj, w]) { app.run() }
            return
        }
        guard AXIsProcessTrusted() else {
            print(L("未获得辅助功能权限"))
            exit(2)
        }
        for fixture in Fixture.allCases { try verify(fixture) }
        print(L("本机窗口预览、实际点击和重复点击抑制通过"))
    }

    static func verify(_ fixture: Fixture) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("count")
        func counter() -> Int { (try? String(contentsOf: file, encoding: .utf8)).flatMap(Int.init) ?? 0 }
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--only-test-window", file.path, fixture.rawValue]
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
            try? FileManager.default.removeItem(at: folder)
        }
        let pid = child.processIdentifier
        let ax = GeminiAccessibility(findTarget: { child.isRunning ? pid : nil })
        let control = ApprovalRunControl(running: true, autoSwitchBackground: false, previewOnly: true)
        let engine = ApproverCore(accessibility: ax, control: control, isTrusted: AXIsProcessTrusted)
        var approvals = 0
        engine.onApprove = { approvals += $0 }
        for _ in 0..<40 {
            if ax.connect(), let win = ax.mainWindow(),
                (ax.attribute(win, kAXTitleAttribute) as String?) == fixture.title
            {
                break
            }
            Thread.sleep(forTimeInterval: 0.08)
        }
        let preview = engine.cycle(control.snapshot()!)
        print(L("只读检查"), preview.status, L("实际点击次数"), counter())
        guard preview.phase == .preview, preview.status.contains(fixture.button), counter() == 0 else {
            throw NSError(domain: "AXWindowTests", code: 1, userInfo: [NSLocalizedDescriptionKey: L("预览未按预期识别测试按钮")])
        }
        control.setPreviewOnly(false)
        for _ in 0..<3 {
            let result = engine.cycle(control.snapshot()!)
            Thread.sleep(forTimeInterval: 0.2)
            print(L("测试窗口"), result.status, L("实际点击次数"), counter())
        }
        guard approvals == 1, counter() == 1 else {
            throw NSError(domain: "AXWindowTests", code: 2, userInfo: [NSLocalizedDescriptionKey: L("重复点击或未点击")])
        }
        control.setRunning(false)
    }
}
