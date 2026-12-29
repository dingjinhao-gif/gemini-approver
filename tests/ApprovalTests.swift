import ApplicationServices
import Foundation

private final class FakeAX: ApprovalAccessibility {
    final class Element {
        let id: String
        let role: String
        var values: [String: Any] = [:]
        var settable: Set<String> = []
        var children: [Element] = []
        var invalidated = false
        var press: () -> AXError = { .success }
        var frame = CGRect(x: 0, y: 0, width: 100, height: 100)

        init(_ id: String, role: String, description: String? = nil) {
            self.id = id
            self.role = role
            values[kAXDescriptionAttribute] = description
        }
    }

    let window = Element("window", role: kAXWindowRole)
    let outline = Element("sidebar", role: kAXOutlineRole)
    var presses: [String] = []
    var setValues: [(String, String)] = []
    var returnSends: [String] = []
    var running = true
    var hasWindow = true
    var userIsInteracting = false
    var reads = 0
    var beforeRead: (Element, String) -> Void = { _, _ in }
    var beforeWindow: () -> Void = {}

    init() { window.children = [outline] }

    func connect() -> Bool { running }
    func mainWindow() -> Element? { beforeWindow(); return hasWindow ? window : nil }
    func attribute<T>(_ element: Element, _ name: String) -> T? {
        reads += 1
        beforeRead(element, name)
        if element.invalidated { return nil }
        if name == kAXRoleAttribute { return element.role as? T }
        if name == kAXChildrenAttribute { return element.children as? T }
        return element.values[name] as? T
    }
    func frame(of element: Element) -> CGRect? { element.frame }
    func sameElement(_ lhs: Element, _ rhs: Element) -> Bool { lhs === rhs }
    func press(_ element: Element) -> AXError { presses.append(element.id); return element.press() }
    func isAttributeSettable(_ element: Element, _ name: String) -> Bool { element.settable.contains(name) }
    func setAttribute(_ element: Element, _ name: String, _ value: AnyObject) -> AXError {
        if element.invalidated { return .invalidUIElement }
        if name == kAXValueAttribute, !element.settable.contains(name) { return .attributeUnsupported }
        element.values[name] = value
        if name == kAXValueAttribute, let text = value as? String { setValues.append((element.id, text)) }
        return .success
    }
    func sendReturn(to element: Element) -> Bool {
        returnSends.append(element.id)
        return true
    }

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
    isTrusted: @escaping () -> Bool = { true }, uptime: @escaping () -> TimeInterval = { 0 }
) -> (ApproverCore<FakeAX>, ApprovalRunControl.Snapshot) {
    let core = ApproverCore(accessibility: ax, control: control, isTrusted: isTrusted,
                            switchInterval: 0, retryInterval: 0, uptime: uptime)
    return (core, control.snapshot()!)
}

private func testMonitorAvailabilityFollowsGeminiAndWindow() {
    let ax = FakeAX()
    let (core, snapshot) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: false))
    ax.running = false
    ax.hasWindow = false
    precondition(core.cycle(snapshot).phase == .waitingForApp)
    ax.running = true
    precondition(core.cycle(snapshot).phase == .waitingForWindow)
    ax.hasWindow = true
    // 窗口出现但标题还未就绪时，不能提前显示正在监视。
    precondition(core.cycle(snapshot).phase == .waitingForWindow)
    ax.activate("首页")
    let ready = core.cycle(snapshot)
    precondition(ready.connected && ready.phase == .monitoring)
    ax.hasWindow = false
    precondition(core.cycle(snapshot).phase == .waitingForWindow)
    ax.running = false
    let stopped = core.cycle(snapshot)
    precondition(!stopped.connected && stopped.phase == .waitingForApp && ax.presses.isEmpty)
}

private func testNewConversationPage() {
    for name in ["新对话", "新聊天", "New Chat", "New chat", "New conversation", "New Conversation"] {
        for preview in [false, true] {
            let ax = FakeAX()
            let control = ApprovalRunControl(running: true, previewOnly: preview)
            let (core, session) = watcher(ax, control: control)
            let history = ax.conversation("history", name: "历史会话")
            ax.outline.children.append(FakeAX.Element("more", role: kAXButtonRole, description: "更多"))
            let button = ax.approval("unexpected")
            ax.activate(name, approval: button)
            let waiting = core.cycle(session)
            precondition(waiting.phase == .waitingForWindow && waiting.connected && ax.presses.isEmpty)
            ax.activate(name, approval: button, selected: history)
            precondition(core.cycle(session).phase == .limited && ax.presses.isEmpty)
            ax.activate(name + "项目", approval: button)
            precondition(core.cycle(session).phase == .limited && ax.presses.isEmpty)
            ax.activate(name, approval: button)
            let sameName = ax.conversation("first", name: name)
            precondition(core.cycle(session).phase == .limited && ax.presses.isEmpty)
            _ = ax.conversation("second", name: name, ready: false)
            precondition(core.cycle(session).phase == .limited && ax.presses.isEmpty)
            ax.window.children = [button]
            precondition(core.cycle(session).phase == .waitingForWindow && ax.presses.isEmpty)
            history.values[kAXDescriptionAttribute] = "“历史会话”"
            ax.activate(name, approval: ax.approval("genuine"), selected: sameName)
            let selected = core.cycle(session)
            precondition(selected.phase == (preview ? .preview : .monitoring))
            precondition(ax.presses == (preview ? [] : ["genuine"]))
        }
    }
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

private func testPhasesAndPreview() {
    let ax = FakeAX()
    let control = ApprovalRunControl(running: true, previewOnly: true)
    var trusted = false
    let (core, session) = watcher(ax, control: control, isTrusted: { trusted })
    precondition(core.cycle(session).phase == .permissionRequired)
    trusted = true
    ax.running = false
    precondition(core.cycle(session).phase == .waitingForApp)
    ax.running = true
    ax.hasWindow = false
    let waiting = core.cycle(session)
    precondition(waiting.connected && waiting.phase == .waitingForWindow)
    ax.hasWindow = true
    _ = ax.conversation("origin", name: "当前任务", ready: false)
    _ = ax.conversation("target", name: "后台任务")
    ax.activate("当前任务", approval: ax.approval("allow"))
    var messages = [String]()
    core.onLog = { _, text, detail in
        messages.append(text)
        precondition(detail == "")
    }
    core.onApprove = { _ in preconditionFailure(L("预览不应该计数")) }
    let preview = core.cycle(session)
    let summary = L("%@ · 后台%lld项待查看", L("当前对话匹配「%@」", "允许"), Int64(1))
    precondition(preview.phase == .preview && preview.status == summary)
    _ = core.cycle(session)
    precondition(messages.count == 1 && messages[0].contains("当前任务") && ax.presses.isEmpty)
    control.setPreviewOnly(false)
    precondition(core.cycle(session).phase == .paused)
    let live = control.snapshot()!
    ax.beforeRead = { element, key in
        if element.id == "allow" && key == kAXDescriptionAttribute { control.setPreviewOnly(true) }
    }
    _ = core.cycle(live)
    precondition(ax.presses.isEmpty)
}

private func testValidateBeforePress() {
    for mutation in ["label", "enabled", "request", "detached", "owner"] {
        let ax = FakeAX()
        let button = ax.approval("button")
        let card = FakeAX.Element("card", role: kAXGroupRole)
        card.values[kAXIdentifierAttribute] = "request-1"
        card.children = [button]
        ax.activate("当前", approval: card)
        let (core, session) = watcher(ax)
        ax.beforeRead = { element, key in
            if element === button && key == kAXDescriptionAttribute {
                ax.beforeWindow = {
                    switch mutation {
                    case "label": button.values[kAXDescriptionAttribute] = "不允许"
                    case "enabled": button.values[kAXEnabledAttribute] = false
                    case "request": card.values[kAXIdentifierAttribute] = "request-2"
                    case "detached": card.children = []
                    default: button.values[kAXWindowAttribute] = FakeAX.Element("other", role: kAXWindowRole)
                    }
                }
            }
        }
        let result = core.cycle(session)
        precondition(ax.presses.isEmpty && result.phase == .limited, mutation)
    }
}

private func testRequestScopeAndGeometry() {
    let ax = FakeAX()
    let button = ax.approval("button")
    ax.window.children = [button]
    let (core, session) = watcher(ax)
    precondition(core.cycle(session).phase == .waitingForWindow)
    ax.window.values[kAXTitleAttribute] = "Gemini - 当前"
    button.frame.origin.x = 500
    precondition(core.cycle(session).phase == .limited)
    button.frame = .zero
    button.values[kAXDescriptionAttribute] = "允许"
    _ = core.cycle(session)
    precondition(ax.presses.isEmpty)
    // Gemini上实测的带快捷键的零尺寸按钮仍可用，即使侧栏隐藏。
    button.values[kAXDescriptionAttribute] = "允许，键盘快捷键为 Command Return"
    _ = core.cycle(session)
    precondition(ax.presses == ["button"])
    let deny = FakeAX.Element("deny", role: kAXButtonRole, description: "Deny")
    let allow = ax.approval("allow")
    allow.values[kAXDescriptionAttribute] = "Allow"
    ax.window.children = [deny, allow]
    _ = core.cycle(session)
    precondition(ax.presses == ["button", "allow"])
}

private func testNoRepeatUntilPromptChanges() {
    for result: AXError in [.success, .cannotComplete] {
        let ax = FakeAX()
        let button = ax.approval("button")
        button.press = { result }
        button.values[kAXIdentifierAttribute] = "request-1"
        ax.activate("当前", approval: button)
        let (core, session) = watcher(ax)
        var count = 0
        core.onApprove = { count += $0 }
        precondition(core.cycle(session).phase == .unconfirmed)
        let rerendered = ax.approval("rerendered")
        rerendered.values[kAXIdentifierAttribute] = "request-1"
        ax.activate("当前", approval: rerendered)
        precondition(core.cycle(session).phase == .unconfirmed)
        precondition(ax.presses == ["button"] && count == (result == .success ? 1 : 0))
        rerendered.values[kAXIdentifierAttribute] = "request-2"
        _ = core.cycle(session)
        precondition(ax.presses == ["button", "rerendered"])
    }
}

private func testReusedContainerAfterEmptyScans() {
    for invalidated in [true, false] {
        let ax = FakeAX()
        let (core, session) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: false))
        func card(_ button: FakeAX.Element) -> FakeAX.Element {
            let container = FakeAX.Element("card", role: kAXGroupRole)
            container.values[kAXIdentifierAttribute] = "reusable-card"
            container.children = [button]
            return container
        }
        let old = ax.approval("old")
        let original = card(old)
        old.press = {
            ax.activate("首页")
            if invalidated { original.invalidated = true }
            else { original.children = [] }
            return .success
        }
        ax.activate("首页", approval: original)
        precondition(core.cycle(session).phase == (invalidated ? .unconfirmed : .monitoring))
        _ = core.cycle(session)
        // 一轮空扫描后卡片重绘，仍然无法区分新旧请求。
        let fresh = ax.approval("fresh")
        ax.activate("首页", approval: card(fresh))
        precondition(core.cycle(session).phase == .unconfirmed && ax.presses == ["old"])
        ax.activate("首页")
        _ = core.cycle(session)
        precondition(core.cycle(session).phase == .monitoring)
        // 同一旧元素不再按。另一个按钮即使用了相同的容器标识也能继续处理。
        ax.activate("首页", approval: card(old))
        precondition(core.cycle(session).phase == .unconfirmed && ax.presses == ["old"])
        ax.activate("首页", approval: card(fresh))
        _ = core.cycle(session)
        precondition(ax.presses == ["old", "fresh"])
    }
}

private func testBackgroundPersistenceAndBackoff() {
    let ax = FakeAX()
    let origin = ax.conversation("origin", name: "首页", ready: false)
    let target = ax.conversation("target", name: "后台")
    let button = ax.approval("persistent")
    button.press = { .success }
    ax.activate("首页")
    target.press = { ax.activate("后台", approval: button); return .success }
    origin.press = { ax.activate("首页"); return .success }
    var now = 0.0
    let (core, session) = watcher(ax, uptime: { now })
    var count = 0
    core.onApprove = { count += $0 }
    precondition(core.cycle(session).phase == .unconfirmed)
    precondition(core.cycle(session).phase == .unconfirmed)
    precondition(ax.presses == ["target", "persistent", "origin"])
    now += 11
    precondition(core.cycle(session).phase == .unconfirmed)
    precondition(ax.presses == ["target", "persistent", "origin", "target", "origin"] && count == 1)
}

private func testStaleAndDelayedBody() {
    for delay in [false, true] {
        let ax = FakeAX()
        let origin = ax.conversation("origin", name: "首页", ready: false)
        let target = ax.conversation("target", name: "后台")
        let old = ax.approval("old")
        let fresh = ax.approval("fresh")
        ax.activate("首页", approval: old, selected: origin)
        target.press = {
            ax.activate("后台", approval: delay ? nil : old, selected: target)
            var reads = 0
            ax.beforeRead = { element, key in
                if element === ax.window && key == kAXChildrenAttribute {
                    reads += 1
                    if delay && reads == 3 {
                        ax.activate("后台", approval: fresh, selected: target)
                    }
                }
            }
            return .success
        }
        origin.press = { ax.activate("首页", selected: origin); return .success }
        let (core, session) = watcher(ax)
        _ = core.cycle(session)
        precondition(ax.presses == (delay ? ["old", "target", "fresh", "origin"] : ["old", "target", "origin"]))
    }
}

private func testSidebarVariantsAndInterruption() {
    for label in ["“Project”, Needs attention", "\"Project\", Waiting for input", "Project，等待确认"] {
        let ax = FakeAX()
        let origin = ax.conversation("origin", name: "Home", ready: false)
        origin.values[kAXDescriptionAttribute] = "Home"
        let target = ax.conversation("target", name: "Project")
        target.values[kAXDescriptionAttribute] = label
        let scroll = FakeAX.Element("scroll", role: kAXScrollAreaRole)
        scroll.frame.size.width = 480
        scroll.children = [ax.outline]
        ax.activate("Home")
        ax.window.children = [scroll]
        target.press = { ax.activate("Project", approval: ax.approval("allow")); return .success }
        origin.press = { ax.activate("Home"); return .success }
        let (core, session) = watcher(ax)
        ax.userIsInteracting = true
        precondition(core.cycle(session).phase == .limited && ax.presses.isEmpty)
        precondition(core.metrics.inputDeferrals == 1 && core.metrics.backgroundVisits == 0)
        ax.userIsInteracting = false
        _ = core.cycle(session)
        precondition(ax.presses == ["target", "allow", "origin"])
        target.press = {
            ax.activate("Project", approval: ax.approval("interrupted"))
            ax.userIsInteracting = true
            return .success
        }
        _ = core.cycle(session)
        precondition(ax.presses == ["target", "allow", "origin", "target"])
    }
}

private func testLegacyAttentionStatus() {
    for label in ["注意", "等待", "输入", "无需注意", "结束等待", "输入已完成"] {
        let ax = FakeAX()
        let origin = ax.conversation("origin", name: "首页", ready: false)
        let target = ax.conversation("target", name: "项目")
        target.values[kAXDescriptionAttribute] = "“项目”，\(label)"
        target.press = { ax.activate("项目", approval: ax.approval("approve")); return .success }
        origin.press = { ax.activate("首页"); return .success }
        ax.activate("首页")
        let (core, session) = watcher(ax)
        _ = core.cycle(session)
        let positive = ["注意", "等待", "输入"].contains(label)
        precondition(ax.presses == (positive ? ["target", "approve", "origin"] : []), label)
    }
}

private func testUnquotedControlsInSelectedRow() {
    for label in ["“当前”", "当前"] {
        let ax = FakeAX()
        let row = FakeAX.Element("row", role: kAXRowRole)
        let origin = FakeAX.Element("origin", role: kAXButtonRole, description: label)
        let more = FakeAX.Element("more", role: kAXButtonRole, description: "更多")
        row.children = [more, origin]
        ax.outline.children = [row]
        let target = ax.conversation("target", name: "后台")
        ax.activate("当前", approval: ax.approval("approve"), selected: row)
        target.press = { ax.activate("后台", approval: ax.approval("other"), selected: target); return .success }
        origin.press = { ax.activate("当前", selected: row); return .success }
        let (core, session) = watcher(ax)
        _ = core.cycle(session)
        precondition(ax.presses == ["approve", "target", "other", "origin"], label)
    }

    // 选中另一条无引号会话、但正文和标题尚未更新时，不能回退到旧标题。
    let ax = FakeAX()
    _ = ax.conversation("previous", name: "旧标题", ready: false)
    let next = FakeAX.Element("next", role: kAXButtonRole, description: "新标题")
    ax.outline.children.append(next)
    ax.activate("旧标题", approval: ax.approval("stale"), selected: next)
    let (core, session) = watcher(ax)
    precondition(core.cycle(session).phase == .limited && ax.presses.isEmpty)
}

private func testMixedLanguageApproval() {
    for (description, label) in [
        ("允许，键盘快捷键为 Command Return", "允许"),
        ("Allow, Keyboard shortcut Command Return", "Allow"),
        ("ALLOW，键盘快捷键为 Command Return", "ALLOW"),
        ("允许 (Keyboard shortcut ⌘↩)", "允许")
    ] {
        let ax = FakeAX()
        let control = ApprovalRunControl(running: true, autoSwitchBackground: false, previewOnly: true)
        let (core, preview) = watcher(ax, control: control)
        let button = ax.approval("ok")
        button.values[kAXDescriptionAttribute] = description
        let title = "Review “API” · 文档100% %@"
        ax.activate(title, approval: button)
        var previews = [String]()
        var clicks = [String]()
        core.onLog = { kind, text, file in
            if kind == .preview {
                precondition(file == "")
                previews.append(text)
            }
            if kind == .foreground { clicks.append(text) }
        }
        let read = core.cycle(preview)
        precondition(read.phase == .preview && read.status.contains(label) && ax.presses.isEmpty)
        precondition(previews.count == 1 && previews[0].contains(title) && previews[0].contains(label))
        control.setPreviewOnly(false)
        let result = core.cycle(control.snapshot()!)
        precondition(result.phase == .monitoring && result.status.contains(label))
        precondition(clicks.count == 1 && clicks[0].contains(label) && ax.presses == ["ok"])
    }
}

private func testNegativeApprovalLabels() {
    for description in ["不允许，键盘快捷键为 Command Return", "Don't allow", "Don’t Allow", "Disallow",
                        "Do not allow, Keyboard shortcut Command Return", "Allow once", "Always allow",
                        "Allow notification access", "不再允许", "允许全部", "Allow (not a shortcut)"] {
        let ax = FakeAX()
        let button = ax.approval("bad")
        button.values[kAXDescriptionAttribute] = description
        ax.activate("Project", approval: button)
        ax.window.children.append(FakeAX.Element("negative", role: kAXButtonRole, description: "Deny"))
        let (core, session) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: false))
        precondition(core.cycle(session).phase == .monitoring && ax.presses.isEmpty, description)
    }
}

private func testQuotedConversationNames() {
    for (name, description) in [
        (#"Review "API" docs"#, #"Review "API" docs, Needs attention"#),
        (#"Review “API” docs"#, #""Review “API” docs", Waiting for approval"#),
        (#"评审"API"文档"#, #"“评审"API"文档”，等待审批"#),
        (#"Review "API" docs"#, #""Review "API" docs", Requires input"#),
        ("审阅“接口”，第二版", "“审阅“接口”，第二版”，等待输入")
    ] {
        let ax = FakeAX()
        let originalName = #"Home "100%" 页面"#
        let origin = ax.conversation("origin", name: originalName, ready: false)
        origin.values[kAXDescriptionAttribute] = originalName
        let target = ax.conversation("target", name: name)
        target.values[kAXDescriptionAttribute] = description
        let button = ax.approval("ok")
        button.values[kAXDescriptionAttribute] = "Allow, Keyboard shortcut Command Return"
        ax.activate(originalName, selected: origin)
        target.press = { ax.activate(name, approval: button, selected: target); return .success }
        origin.press = { ax.activate(originalName, selected: origin); return .success }
        let (core, session) = watcher(ax)
        var logs = [String]()
        core.onLog = { kind, text, _ in if kind == .background { logs.append(text) } }
        let result = core.cycle(session)
        precondition(result.phase == .monitoring && ax.presses == ["target", "ok", "origin"], description)
        precondition(logs.count == 1 && logs[0].contains("Allow") && result.status.contains("Allow"))
    }
    let ax = FakeAX()
    let wrong = ax.conversation("wrong", name: "API")
    wrong.values[kAXDescriptionAttribute] = #"Review "API" docs, Needs attention"#
    ax.activate("API", approval: ax.approval("unexpected"), selected: wrong)
    let (core, session) = watcher(ax)
    precondition(core.cycle(session).phase == .limited && ax.presses.isEmpty)
}

private func testEnglishSidebarStatus() {
    let active = ["NEEDS ATTENTION", "Requires attention", "Needs input", "Waiting for input",
                  "Waiting for approval", "Awaiting approval", "Requires approval"]
    let inactive = ["No input needed", "Not waiting for approval", "Needs attention resolved",
                    "Waiting for input cancelled", "Does not require attention", "Input received"]
    for status in active + inactive {
        let ax = FakeAX()
        let origin = ax.conversation("origin", name: "Home", ready: false)
        let target = ax.conversation("target", name: "Task")
        target.values[kAXDescriptionAttribute] = "\"Task\", \(status)"
        target.press = { ax.activate("Task", approval: ax.approval("approve")); return .success }
        origin.press = { ax.activate("Home"); return .success }
        ax.activate("Home")
        let (core, session) = watcher(ax)
        _ = core.cycle(session)
        precondition(ax.presses == (active.contains(status) ? ["target", "approve", "origin"] : []), status)
    }
}

private func testBoundedBackgroundScan() {
    let ax = FakeAX()
    let origin = ax.conversation("origin", name: "首页", ready: false)
    origin.press = { ax.activate("首页"); return .success }
    for index in 0..<100 {
        let name = "row\(index)"
        let target = ax.conversation(name, name: name)
        target.press = { ax.activate(name); return .success }
    }
    ax.activate("首页")
    let (core, session) = watcher(ax)
    _ = core.cycle(session)
    print(L("101个模拟会话，首轮读取%lld次，含切回共切换%lld次", Int64(ax.reads), Int64(ax.presses.count)))
    precondition(ax.presses == ["row0", "row1", "origin"] && ax.reads < 5000)
    precondition(core.metrics.backgroundVisits == 2 && core.metrics.noMatchVisits == 2)
    _ = core.cycle(session)
    precondition(ax.presses.suffix(3) == ["row2", "row3", "origin"])
}

private func testFolderAccessPrompt() {
    // 文件夹访问授权卡片：取消 Esc + 允许 ⌘↵（支持 AXDescription 与 AXTitle，以及“正在等待输入”状态）
    do {
        let ax = FakeAX()
        let cancel = FakeAX.Element("cancel", role: kAXButtonRole)
        cancel.values[kAXTitleAttribute] = "取消 Esc"
        let allow = FakeAX.Element("allow-folder", role: kAXButtonRole)
        allow.values[kAXTitleAttribute] = "允许 ⌘↵"
        let card = FakeAX.Element("folder-card", role: kAXGroupRole)
        card.children = [cancel, allow]
        allow.press = { card.children.removeAll { $0 === allow }; return .success }
        ax.activate("39_正式接收器", approval: card)
        let (core, session) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: false))
        let result = core.cycle(session)
        precondition(result.phase == .monitoring && result.status.contains("允许") && ax.presses == ["allow-folder"])
    }
    do {
        let ax = FakeAX()
        let cancel = FakeAX.Element("cancel", role: kAXButtonRole, description: "Cancel Esc")
        let allow = FakeAX.Element("allow-en", role: kAXButtonRole, description: "Allow")
        let card = FakeAX.Element("folder-card-en", role: kAXGroupRole)
        card.children = [cancel, allow]
        allow.press = { card.children.removeAll { $0 === allow }; return .success }
        ax.activate("Workspace", approval: card)
        let (core, session) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: false))
        _ = core.cycle(session)
        precondition(ax.presses == ["allow-en"])
    }
    do {
        let ax = FakeAX()
        let home = ax.conversation("home", name: "首页", ready: false)
        let bg = ax.conversation("bg", name: "39_正式接收器", ready: false)
        bg.values[kAXDescriptionAttribute] = "“39_正式接收器”，正在等待输入"
        let cancel = FakeAX.Element("cancel-bg", role: kAXButtonRole)
        cancel.values[kAXTitleAttribute] = "取消"
        let allow = FakeAX.Element("allow-bg", role: kAXButtonRole)
        allow.values[kAXTitleAttribute] = "允许"
        let bgCard = FakeAX.Element("bg-card", role: kAXGroupRole)
        bgCard.children = [cancel, allow]
        allow.press = { bgCard.children.removeAll { $0 === allow }; return .success }
        bg.press = { ax.activate("39_正式接收器", approval: bgCard, selected: bg); return .success }
        home.press = { ax.activate("首页", selected: home); return .success }
        ax.activate("首页", selected: home)
        let (core, session) = watcher(ax)
        _ = core.cycle(session)
        precondition(ax.presses == ["bg", "allow-bg", "home"])
    }
}

private func testAutoContinueOnStepLimit() {
    // 1. 关键词判定单元测试（含防误触回归：讨论“步数上限自动继续”功能本身或反引号代码不能误触发）
    typealias Watcher = ApproverCore<FakeAX>
    precondition(Watcher.shouldAutoContinue(tailText: "剩余 2 项收尾（受本轮步数上限暂停，回复“继续”即可 15 秒完成）", lastBlock: "剩余 2 项收尾（受本轮步数上限暂停，回复“继续”即可 15 秒完成）"))
    precondition(Watcher.shouldAutoContinue(tailText: "Hit the tool call limit. Reply \"continue\" to resume.", lastBlock: "Hit the tool call limit."))
    precondition(Watcher.shouldAutoContinue(tailText: "本轮已达步数限制暂停，请继续完成剩余步骤。", lastBlock: "本轮已达步数限制暂停，请继续完成剩余步骤。"))
    precondition(!Watcher.shouldAutoContinue(tailText: "在界面里打开「设置 → 步数上限自动继续」并确保自动审批处于开启状态即可使用。", lastBlock: "在界面里打开「设置 → 步数上限自动继续」并确保自动审批处于开启状态即可使用。"))
    precondition(!Watcher.shouldAutoContinue(tailText: "代码里匹配 `回复“继续”` 等短语。", lastBlock: "代码里匹配 `回复“继续”` 等短语。"))
    precondition(!Watcher.shouldAutoContinue(tailText: "受本轮步数上限暂停，回复“继续”即可", lastBlock: "继续"))
    precondition(!Watcher.shouldAutoContinue(tailText: "全部任务已完成，没有遗留项。", lastBlock: "全部任务已完成"))

    // 1.5 原生「停止」+「继续」卡片按钮（默认关闭时不点，开启后前台和后台都能直接点「继续」）
    do {
        let ax = FakeAX()
        let stop = FakeAX.Element("stop-card", role: kAXButtonRole, description: "停止")
        let cont = FakeAX.Element("continue-card", role: kAXButtonRole, description: "继续")
        let card = FakeAX.Element("step-limit-card", role: kAXGroupRole)
        card.children = [stop, cont]
        cont.press = { card.children.removeAll { $0 === cont }; return .success }
        ax.activate("自研投屏设计", approval: card)

        // 默认关闭时不点
        let (coreOff, sessionOff) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: false, autoContinue: false))
        _ = coreOff.cycle(sessionOff)
        precondition(ax.presses.isEmpty)

        // 开启自动继续后直接点击「继续」
        let (coreOn, sessionOn) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: false, autoContinue: true))
        let res = coreOn.cycle(sessionOn)
        precondition(res.phase == .monitoring && res.status.contains("继续") && ax.presses == ["continue-card"])
    }
    do {
        // 后台对话出现原生「停止」+「继续」卡片（侧栏标记“需要注意”），开启自动继续后可切过去点并切回
        let ax = FakeAX()
        let home = ax.conversation("home", name: "gemini助手", ready: false)
        let bg = ax.conversation("bg", name: "自研投屏设计", ready: true)
        let stop = FakeAX.Element("bg-stop", role: kAXButtonRole, description: "停止")
        let cont = FakeAX.Element("bg-continue", role: kAXButtonRole, description: "继续")
        let card = FakeAX.Element("bg-step-card", role: kAXGroupRole)
        card.children = [stop, cont]
        cont.press = { card.children.removeAll { $0 === cont }; return .success }
        bg.press = { ax.activate("自研投屏设计", approval: card, selected: bg); return .success }
        home.press = { ax.activate("gemini助手", selected: home); return .success }
        ax.activate("gemini助手", selected: home)
        let (core, session) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: true, autoContinue: true))
        _ = core.cycle(session)
        precondition(ax.presses == ["bg", "bg-continue", "home"])
    }

    func makeScene(_ ax: FakeAX, messageText: String, composerText: String = "", withSendButton: Bool = true, withStopButton: Bool = false) -> (FakeAX.Element, FakeAX.Element) {
        let msg = FakeAX.Element("msg", role: kAXTextAreaRole)
        msg.values[kAXValueAttribute] = messageText
        msg.frame = CGRect(x: 10, y: 10, width: 80, height: 40)

        let composer = FakeAX.Element("composer", role: kAXTextAreaRole, description: "接下来做什么？")
        composer.values[kAXValueAttribute] = composerText
        composer.settable.insert(kAXValueAttribute)
        composer.frame = CGRect(x: 10, y: 60, width: 80, height: 30)

        var nodes = [msg, composer]
        if withSendButton {
            let send = FakeAX.Element("send", role: kAXButtonRole, description: "发送")
            send.frame = CGRect(x: 80, y: 65, width: 15, height: 15)
            nodes.append(send)
        }
        if withStopButton {
            let stop = FakeAX.Element("stop", role: kAXButtonRole, description: "停止回复")
            stop.frame = CGRect(x: 80, y: 65, width: 15, height: 15)
            nodes.append(stop)
        }
        let body = FakeAX.Element("body", role: kAXGroupRole)
        body.children = nodes
        ax.activate("长任务", approval: body)
        return (msg, composer)
    }

    // 2. 默认关闭时不触发
    do {
        let ax = FakeAX()
        _ = makeScene(ax, messageText: "受本轮步数上限暂停，回复“继续”即可完成")
        let (core, session) = watcher(ax, control: ApprovalRunControl(running: true, autoSwitchBackground: false))
        _ = core.cycle(session)
        precondition(ax.setValues.isEmpty && ax.presses.isEmpty && ax.returnSends.isEmpty)
    }

    // 3. 开启后通过发送按钮触发；同条不重复；草稿不覆盖；生成中不触发；上限3次后暂停；新回复重置计数
    do {
        let ax = FakeAX()
        var now = 100.0
        let control = ApprovalRunControl(running: true, autoSwitchBackground: false, autoContinue: true)
        let (core, session) = watcher(ax, control: control, uptime: { now })
        var warnings = [String]()
        core.onLog = { kind, text, _ in if kind == .warning { warnings.append(text) } }

        // 正在生成时不触发
        _ = makeScene(ax, messageText: "受本轮步数上限暂停，回复“继续”即可", withStopButton: true)
        _ = core.cycle(session)
        precondition(ax.setValues.isEmpty && ax.presses.isEmpty)

        // 输入框已有草稿时不触发
        _ = makeScene(ax, messageText: "受本轮步数上限暂停，回复“继续”即可", composerText: "我先改一下需求")
        _ = core.cycle(session)
        precondition(ax.setValues.isEmpty && ax.presses.isEmpty)

        // 第1次触发（有发送按钮）
        let (msg1, _) = makeScene(ax, messageText: "受本轮步数上限暂停，回复“继续”即可（第1轮）", withSendButton: true)
        let r1 = core.cycle(session)
        precondition(r1.status.contains("1/3") && ax.setValues.count == 1 && ax.setValues[0].1 == "继续" && ax.presses == ["send"])

        // 同一条消息不重复发送
        now += 20
        _ = core.cycle(session)
        precondition(ax.setValues.count == 1)

        // 冷却期内即使消息变化也不发
        msg1.values[kAXValueAttribute] = "受本轮步数上限暂停，回复“继续”即可（第2轮）"
        now -= 15
        _ = core.cycle(session)
        precondition(ax.setValues.count == 1)

        // 第2次触发（无发送按钮，回退到回车发送）
        now += 20
        _ = makeScene(ax, messageText: "受本轮步数上限暂停，回复“继续”即可（第2轮）", withSendButton: false)
        let r2 = core.cycle(session)
        precondition(r2.status.contains("2/3") && ax.setValues.count == 2 && ax.returnSends == ["composer"])

        // 第3次触发
        now += 20
        _ = makeScene(ax, messageText: "受本轮步数上限暂停，回复“继续”即可（第3轮）", withSendButton: true)
        let r3 = core.cycle(session)
        precondition(r3.status.contains("3/3") && ax.setValues.count == 3)

        // 第4次触发被上限3次拦住，记录1次告警
        now += 20
        _ = makeScene(ax, messageText: "受本轮步数上限暂停，回复“继续”即可（第4轮）", withSendButton: true)
        _ = core.cycle(session)
        precondition(ax.setValues.count == 3 && warnings.count == 1)
        // 再次扫描不重复刷告警
        now += 20
        _ = core.cycle(session)
        precondition(warnings.count == 1)

        // 收到正常回复后自动重置连续计数，再次遇到步数上限可重新从 1/3 开始
        _ = makeScene(ax, messageText: "已完成全部构建和验证。")
        _ = core.cycle(session)
        now += 20
        _ = makeScene(ax, messageText: "新任务受步数上限暂停，回复“继续”即可", withSendButton: true)
        let rReset = core.cycle(session)
        precondition(rReset.status.contains("1/3") && ax.setValues.count == 4)
    }

    // 4. 仅预览模式只提示不发送
    do {
        let ax = FakeAX()
        _ = makeScene(ax, messageText: "受本轮步数上限暂停，回复“继续”即可")
        let control = ApprovalRunControl(running: true, autoSwitchBackground: false, previewOnly: true, autoContinue: true)
        let (core, session) = watcher(ax, control: control)
        let res = core.cycle(session)
        precondition(res.phase == .preview && res.status == L("当前对话可自动继续") && ax.setValues.isEmpty && ax.presses.isEmpty)
    }
}

private func testPinnedConversationNames() {
    for (name, description) in [
        ("carplay", "“carplay，已固定”，需要注意"),
        ("carplay", #""carplay, pinned", Needs attention"#),
        ("carplay", "carplay，已固定，需要注意"),
    ] {
        let ax = FakeAX()
        let current = ax.conversation("current", name: name)
        current.values[kAXDescriptionAttribute] = description
        let other = ax.conversation("other", name: "gemini助手", ready: false)
        other.values[kAXDescriptionAttribute] = "“gemini助手”，进行中"
        let button = ax.approval("ok")
        ax.activate(name, approval: button)
        let (core, session) = watcher(ax)
        let result = core.cycle(session)
        precondition(result.phase == .monitoring && ax.presses == ["ok"], description)
    }
    do {
        let ax = FakeAX()
        let origin = ax.conversation("origin", name: "carplay", ready: false)
        origin.values[kAXDescriptionAttribute] = "carplay，已固定"
        let target = ax.conversation("target", name: "任务B")
        target.values[kAXDescriptionAttribute] = "“任务B”，需要注意"
        let button = ax.approval("ok")
        ax.activate("carplay")
        target.press = { ax.activate("任务B", approval: button, selected: target); return .success }
        origin.press = { ax.activate("carplay", selected: origin); return .success }
        let (core, session) = watcher(ax)
        let result = core.cycle(session)
        precondition(result.phase == .monitoring && ax.presses == ["target", "ok", "origin"])
    }
}

@main
struct ApprovalTests {
    static func main() {
        testMonitorAvailabilityFollowsGeminiAndWindow()
        testNewConversationPage()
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
        testPhasesAndPreview()
        testValidateBeforePress()
        testRequestScopeAndGeometry()
        testNoRepeatUntilPromptChanges()
        testReusedContainerAfterEmptyScans()
        testBackgroundPersistenceAndBackoff()
        testStaleAndDelayedBody()
        testSidebarVariantsAndInterruption()
        testLegacyAttentionStatus()
        testUnquotedControlsInSelectedRow()
        testMixedLanguageApproval()
        testNegativeApprovalLabels()
        testQuotedConversationNames()
        testEnglishSidebarStatus()
        testBoundedBackgroundScan()
        testFolderAccessPrompt()
        testAutoContinueOnStepLimit()
        testPinnedConversationNames()
        print(L("%lld组自动审批回归测试通过", Int64(32)))
    }
}
