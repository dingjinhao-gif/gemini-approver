import ApplicationServices
import Foundation

private final class FakeAX: ApprovalAccessibility {
    final class Element {
        let id: String
        let role: String
        var values: [String: Any] = [:]
        var children: [Element] = []
        var press: () -> AXError = { .success }

        init(_ id: String, role: String, description: String? = nil) {
            self.id = id
            self.role = role
            values[kAXDescriptionAttribute] = description
        }
    }

    let window = Element("window", role: kAXWindowRole)
    let outline = Element("sidebar", role: kAXOutlineRole)
    var geminiIsRunning = true
    var windowIsAvailable = true
    var presses: [String] = []
    var beforeRead: (Element, String) -> Void = { _, _ in }
    var beforeWindow: () -> Void = {}

    init() { window.children = [outline] }

    func connect() -> Bool { geminiIsRunning }
    func mainWindow() -> Element? {
        beforeWindow()
        return windowIsAvailable ? window : nil
    }
    func attribute<T>(_ element: Element, _ name: String) -> T? {
        beforeRead(element, name)
        if name == kAXRoleAttribute { return element.role as? T }
        if name == kAXChildrenAttribute { return element.children as? T }
        return element.values[name] as? T
    }
    func frame(of element: Element) -> CGRect? { CGRect(x: 0, y: 0, width: 100, height: 100) }
    func sameElement(_ lhs: Element, _ rhs: Element) -> Bool { lhs === rhs }
    func press(_ element: Element) -> AXError { presses.append(element.id); return element.press() }

    func conversation(_ id: String, name: String, ready: Bool = true) -> Element {
        let status = ready ? "，需要注意" : ""
        let element = Element(id, role: kAXButtonRole, description: "“\(name)”\(status)")
        element.values[kAXIdentifierAttribute] = id
        outline.children.append(element)
        return element
    }

    func activate(_ name: String, approval: Element? = nil, selected: Element? = nil) {
        window.values[kAXTitleAttribute] = "Gemini - \(name)"
        outline.values[kAXSelectedChildrenAttribute] = selected.map { [$0] }
        window.children = [outline] + (approval.map { [$0] } ?? [])
    }

    func approval(_ id: String, result: AXError = .success) -> Element {
        let element = Element(id, role: kAXButtonRole, description: "允许，键盘快捷键为 Command Return")
        element.press = { [weak self, weak element] in
            if result == .success, let self, let element {
                self.window.children.removeAll { $0 === element }
            }
            return result
        }
        return element
    }
}

private func watcher(
    _ ax: FakeAX, control: ApprovalRunControl = ApprovalRunControl(running: true),
    isTrusted: @escaping () -> Bool = { true }
) -> (ApproverCore<FakeAX>, ApprovalRunControl.Snapshot) {
    let core = ApproverCore(accessibility: ax, control: control, isTrusted: isTrusted,
                            switchInterval: 0, retryInterval: 0)
    return (core, control.snapshot()!)
}

private func testMonitorAvailabilityFollowsGeminiAndWindow() {
    let ax = FakeAX()
    let (core, snapshot) = watcher(ax)

    ax.geminiIsRunning = false
    ax.windowIsAvailable = false
    precondition(core.cycle(snapshot).availability == .geminiNotRunning)

    ax.geminiIsRunning = true
    precondition(core.cycle(snapshot).availability == .waitingForWindow)

    ax.windowIsAvailable = true
    precondition(core.cycle(snapshot).availability == .windowAvailable)

    ax.windowIsAvailable = false
    precondition(core.cycle(snapshot).availability == .waitingForWindow)

    ax.geminiIsRunning = false
    precondition(core.cycle(snapshot).availability == .geminiNotRunning)
    precondition(ax.presses.isEmpty)
}

private func testLabels() {
    typealias Watcher = ApproverCore<FakeAX>
    let allow = ["允许", "允许，键盘快捷键为 Command Return", "Allow", "ALLOW, Keyboard shortcut Command Return"]
    let reject = ["不允许", "不允许，键盘快捷键为 Command Return", "Disallow，快捷键为 Command Return",
                  "Changes you allow, keyboard shortcut Command Return", "Allow notification access"]
    precondition(allow.allSatisfy(Watcher.isApprovalLabel))
    precondition(!reject.contains(where: Watcher.isApprovalLabel))
}

private func testPauseAndRestartWhileReadingButton() {
    let control = ApprovalRunControl(running: true)
    let ax = FakeAX()
    let allow = ax.approval("approve")
    ax.activate("首页", approval: allow)
    let (core, snapshot) = watcher(ax, control: control)
    ax.beforeRead = { element, key in
        if element === allow && key == kAXDescriptionAttribute {
            control.setRunning(false)
            control.setRunning(true)
        }
    }
    _ = core.cycle(snapshot)
    precondition(ax.presses.isEmpty && !control.isCurrent(snapshot))
    ax.beforeRead = { _, _ in }
    _ = core.cycle(control.snapshot()!)
    precondition(ax.presses == ["approve"])
}

private func testBackgroundToggleWhileSwitching() {
    let control = ApprovalRunControl(running: true)
    let ax = FakeAX()
    _ = ax.conversation("origin", name: "首页", ready: false)
    let target = ax.conversation("target", name: "第二项")
    let allow = ax.approval("approve target")
    ax.activate("首页")
    target.press = {
        ax.activate("第二项", approval: allow)
        control.setAutoSwitchBackground(false)
        return .success
    }
    let (core, snapshot) = watcher(ax, control: control)
    _ = core.cycle(snapshot)
    precondition(ax.presses == ["target"] && !control.isCurrent(snapshot))
}

private func testFailedSwitch() {
    let ax = FakeAX()
    _ = ax.conversation("origin", name: "首页", ready: false)
    let target = ax.conversation("target", name: "第二项")
    let allow = ax.approval("approve origin")
    ax.activate("首页")
    // A new prompt arrives in the original conversation while the switch fails.
    target.press = { ax.activate("首页", approval: allow); return .cannotComplete }
    let (core, snapshot) = watcher(ax)
    _ = core.cycle(snapshot)
    precondition(ax.presses == ["target"])
}

private func testSwitchWithoutRenderedTitle() {
    let ax = FakeAX()
    _ = ax.conversation("origin", name: "首页", ready: false)
    let target = ax.conversation("target", name: "第二项")
    let allow = ax.approval("approve target")
    ax.activate("首页")
    target.press = {
        ax.activate("第二项", approval: allow, selected: target)
        ax.window.values[kAXTitleAttribute] = nil
        return .success
    }
    let (core, snapshot) = watcher(ax)
    _ = core.cycle(snapshot)
    precondition(ax.presses == ["target"])
}

private func testRestoreAfterUnavailableBackgroundTarget() {
    for error: AXError in [.actionUnsupported, .cannotComplete] {
        let ax = FakeAX()
        let origin = ax.conversation("origin", name: "首页", ready: false)
        let first = ax.conversation("first", name: "第一项")
        let second = ax.conversation("second", name: "第二项")
        let allow = ax.approval("approve first")
        ax.activate("首页")
        first.press = { ax.activate("第一项", approval: allow); return .success }
        second.press = { error }
        origin.press = { ax.activate("首页"); return .success }
        let (core, snapshot) = watcher(ax)
        _ = core.cycle(snapshot)
        let expected = ["first", "approve first", "second"]
        precondition(ax.presses == (error == .actionUnsupported ? expected + ["origin"] : expected))
    }
}

private func testForegroundBeforeBackgroundAndExactRestore() {
    let ax = FakeAX()
    let target = ax.conversation("target", name: "第二项")
    _ = ax.conversation("wrong restore", name: "项目", ready: false)
    let origin = ax.conversation("origin", name: "项目迁移")
    let allowOrigin = ax.approval("approve origin")
    let allowTarget = ax.approval("approve target")
    ax.activate("项目迁移", approval: allowOrigin)
    target.press = { ax.activate("第二项", approval: allowTarget); return .success }
    origin.press = { ax.activate("项目迁移"); return .success }
    let (core, snapshot) = watcher(ax)
    var count = 0
    core.onApprove = { count += $0 }
    _ = core.cycle(snapshot)
    precondition(ax.presses == ["approve origin", "target", "approve target", "origin"] && count == 2)
}

private func testDuplicateTitles() {
    for exposesSelection in [false, true] {
        let ax = FakeAX()
        let origin = ax.conversation("origin", name: "同名", ready: false)
        let target = ax.conversation("target", name: "同名")
        let allowTarget = ax.approval("approve target")
        ax.activate("同名", selected: exposesSelection ? origin : nil)
        target.press = { ax.activate("同名", approval: allowTarget, selected: target); return .success }
        origin.press = { ax.activate("同名", selected: origin); return .success }
        let (core, snapshot) = watcher(ax)
        _ = core.cycle(snapshot)
        precondition(ax.presses == (exposesSelection ? ["target", "approve target", "origin"] : []))
    }
}

private func testForegroundSelectionDuringTransition() {
    let ax = FakeAX()
    _ = ax.conversation("origin", name: "首页", ready: false)
    let target = ax.conversation("target", name: "第二项")
    let allow = ax.approval("approve origin")
    ax.activate("首页", approval: allow, selected: target)
    let (core, snapshot) = watcher(ax)
    _ = core.cycle(snapshot)
    precondition(ax.presses.isEmpty)

    // Foreground-only mode still works when the sidebar is hidden or unavailable.
    let control = ApprovalRunControl(running: true, autoSwitchBackground: false)
    ax.window.children = [allow]
    let (foreground, foregroundSnapshot) = watcher(ax, control: control)
    _ = foreground.cycle(foregroundSnapshot)
    precondition(ax.presses == ["approve origin"])
}

private func testUserChangesSelection() {
    let ax = FakeAX()
    _ = ax.conversation("origin", name: "首页", ready: false)
    let target = ax.conversation("target", name: "第二项")
    _ = ax.conversation("manual", name: "手动选择", ready: false)
    let allowTarget = ax.approval("approve target")
    let allowManual = ax.approval("approve manual")
    ax.activate("首页")
    target.press = { ax.activate("第二项", approval: allowTarget); return .success }
    ax.beforeRead = { element, key in
        if element === allowTarget && key == kAXDescriptionAttribute {
            ax.activate("手动选择", approval: allowManual)
        }
    }
    let (core, snapshot) = watcher(ax)
    _ = core.cycle(snapshot)
    precondition(ax.presses == ["target"])
    precondition(ax.window.values[kAXTitleAttribute] as? String == "Gemini - 手动选择")
}

private func testDelayedActivation() {
    let ax = FakeAX()
    let origin = ax.conversation("origin", name: "首页", ready: false)
    let target = ax.conversation("target", name: "第二项")
    let allow = ax.approval("approve target")
    ax.activate("首页")
    target.press = {
        var reads = 0
        ax.beforeWindow = {
            reads += 1
            if reads == 3 {
                ax.beforeWindow = {}
                ax.activate("第二项", approval: allow)
            }
        }
        return .success
    }
    origin.press = { ax.activate("首页"); return .success }
    let (core, snapshot) = watcher(ax)
    _ = core.cycle(snapshot)
    precondition(ax.presses == ["target", "approve target", "origin"])
}

private func testCountsAndPermission() {
    let ax = FakeAX()
    let allow = ax.approval("approve", result: .cannotComplete)
    ax.activate("首页", approval: allow)
    var isTrusted = true
    let (core, snapshot) = watcher(ax, isTrusted: { isTrusted })
    var count = 0
    core.onApprove = { count += $0 }
    _ = core.cycle(snapshot)
    precondition(ax.presses == ["approve"] && count == 0)
    ax.beforeRead = { _, key in
        if key == kAXDescriptionAttribute { isTrusted = false }
    }
    _ = core.cycle(snapshot)
    precondition(ax.presses == ["approve"] && count == 0)
}

@main
struct ApprovalTests {
    static func main() {
        testMonitorAvailabilityFollowsGeminiAndWindow()
        testLabels()
        testPauseAndRestartWhileReadingButton()
        testBackgroundToggleWhileSwitching()
        testFailedSwitch()
        testSwitchWithoutRenderedTitle()
        testRestoreAfterUnavailableBackgroundTarget()
        testForegroundBeforeBackgroundAndExactRestore()
        testDuplicateTitles()
        testForegroundSelectionDuringTransition()
        testUserChangesSelection()
        testDelayedActivation()
        testCountsAndPermission()
        print("13 组自动审批回归测试通过")
    }
}
