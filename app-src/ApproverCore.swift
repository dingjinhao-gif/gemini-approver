import ApplicationServices
import Cocoa

enum LogKind {
    case foreground, background, warning, system, bridge, preview
}

enum ApprovalPhase: Equatable, Sendable {
    case paused, permissionRequired, waitingForApp, waitingForWindow
    case monitoring, preview, limited, unconfirmed
}

// 仅在内存中累计本次运行的指标，不记录用户输入、会话名或命令。
struct ApprovalMetrics: Equatable, Sendable {
    var lastCycleMilliseconds = 0
    var backgroundVisits = 0
    var noMatchVisits = 0
    var inputDeferrals = 0
}

func findGemini() -> pid_t? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.GeminiMacOS")
        .first?.processIdentifier
}

protocol ApprovalAccessibility {
    associatedtype Element

    func connect() -> Bool
    func mainWindow() -> Element?
    func attribute<T>(_ element: Element, _ name: String) -> T?
    func frame(of element: Element) -> CGRect?
    func sameElement(_ lhs: Element, _ rhs: Element) -> Bool
    func press(_ element: Element) -> AXError
    func isAttributeSettable(_ element: Element, _ name: String) -> Bool
    func setAttribute(_ element: Element, _ name: String, _ value: AnyObject) -> AXError
    func sendReturn(to element: Element) -> Bool
    var userIsInteracting: Bool { get }
}

extension ApprovalAccessibility {
    func isAttributeSettable(_ element: Element, _ name: String) -> Bool { false }
    func setAttribute(_ element: Element, _ name: String, _ value: AnyObject) -> AXError { .actionUnsupported }
    func sendReturn(to element: Element) -> Bool { false }
    var userIsInteracting: Bool { false }
}

final class GeminiAccessibility: ApprovalAccessibility {
    private var pid: pid_t?
    private var application: AXUIElement?

    private let findTarget: () -> pid_t?

    init(findTarget: @escaping () -> pid_t? = findGemini) {
        self.findTarget = findTarget
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 5)
    }

    func connect() -> Bool {
        guard let found = findTarget() else {
            pid = nil
            application = nil
            return false
        }
        if pid != found {
            pid = found
            application = AXUIElementCreateApplication(found)
        }
        return true
    }

    func mainWindow() -> AXUIElement? {
        guard let application else { return nil }
        if let window: AXUIElement = attribute(application, kAXMainWindowAttribute) { return window }
        let windows: [AXUIElement] = attribute(application, kAXWindowsAttribute) ?? []
        return windows.count == 1 ? windows.first : nil
    }

    func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    func frame(of element: AXUIElement) -> CGRect? {
        guard let position: CFTypeRef = attribute(element, kAXPositionAttribute),
              let size: CFTypeRef = attribute(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }

    func sameElement(_ lhs: AXUIElement, _ rhs: AXUIElement) -> Bool { CFEqual(lhs, rhs) }

    func press(_ element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    func isAttributeSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    func setAttribute(_ element: AXUIElement, _ name: String, _ value: AnyObject) -> AXError {
        AXUIElementSetAttributeValue(element, name as CFString, value)
    }

    func sendReturn(to element: AXUIElement) -> Bool {
        guard let pid else { return false }
        _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false) else { return false }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    var userIsInteracting: Bool {
        guard let pid, NSRunningApplication(processIdentifier: pid)?.isActive == true else { return false }
        // 只读最近一次输入距今的时间，不监听或记录用户输入的内容。
        let events: [CGEventType] = [.keyDown, .leftMouseDown, .leftMouseDragged, .scrollWheel]
        return events.contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < 2
        }
    }
}

final class ApprovalRunControl {
    struct Snapshot {
        fileprivate let generation: UInt64
        let autoSwitchBackground: Bool
        let previewOnly: Bool
        let autoContinue: Bool
    }

    private let condition = NSCondition()
    private var generation: UInt64 = 0
    private var running: Bool
    private var autoSwitchBackground: Bool
    private var previewOnly: Bool
    private var autoContinue: Bool

    init(running: Bool = false, autoSwitchBackground: Bool = true, previewOnly: Bool = false, autoContinue: Bool = false) {
        self.running = running
        self.autoSwitchBackground = autoSwitchBackground
        self.previewOnly = previewOnly
        self.autoContinue = autoContinue
    }

    func setRunning(_ running: Bool) {
        condition.lock()
        defer { condition.unlock() }
        guard self.running != running else { return }
        self.running = running
        invalidate()
    }

    func setAutoSwitchBackground(_ enabled: Bool) {
        condition.lock()
        defer { condition.unlock() }
        guard autoSwitchBackground != enabled else { return }
        autoSwitchBackground = enabled
        invalidate()
    }

    func setPreviewOnly(_ enabled: Bool) {
        condition.lock()
        defer { condition.unlock() }
        guard previewOnly != enabled else { return }
        previewOnly = enabled
        invalidate()
    }

    func setAutoContinue(_ enabled: Bool) {
        condition.lock()
        defer { condition.unlock() }
        guard autoContinue != enabled else { return }
        autoContinue = enabled
        invalidate()
    }

    private func invalidate() {
        generation &+= 1
        condition.broadcast()
    }

    func snapshot() -> Snapshot? {
        condition.lock()
        defer { condition.unlock() }
        guard running else { return nil }
        return Snapshot(generation: generation, autoSwitchBackground: autoSwitchBackground,
                        previewOnly: previewOnly, autoContinue: autoContinue)
    }

    func isCurrent(_ snapshot: Snapshot) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return running && generation == snapshot.generation
    }

    func wait(_ seconds: TimeInterval, for snapshot: Snapshot) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        condition.lock()
        defer { condition.unlock() }
        while running && generation == snapshot.generation {
            if !condition.wait(until: deadline) { break }
        }
        return running && generation == snapshot.generation
    }
}

final class ApproverCore<AX: ApprovalAccessibility> {
    typealias Element = AX.Element
    typealias CycleResult = (status: String, connected: Bool, phase: ApprovalPhase)
    private typealias Session = ApprovalRunControl.Snapshot

    private struct ConversationKey: Hashable {
        let name: String
        let identifier: String?
    }

    private struct Conversation {
        let element: Element
        let name: String
        let status: String
        let selected: Bool
        var identifier: String?

        var key: ConversationKey { ConversationKey(name: name, identifier: identifier) }

        var needsAttention: Bool {
            ApproverCore.isAttentionStatus(status)
        }
    }

    private struct Window {
        let element: Element
        let title: String
        let conversations: [Conversation]
        let unresolvedSelection: Bool

        var conversationName: String {
            let prefix = "Gemini - "
            return title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
        }

        // 目标应用的语言可能和本应用不同。只核对Gemini暴露的完整标题。
        private var hasNewChatTitle: Bool {
            let titles = ["gemini - 新对话", "gemini - 新聊天", "gemini - new chat", "gemini - new conversation"]
            return titles.contains(title.lowercased())
        }

        var isNewChatPage: Bool {
            !unresolvedSelection && hasNewChatTitle &&
                !conversations.contains(where: { $0.selected || $0.name == conversationName })
        }

        var selection: Conversation? {
            guard !unresolvedSelection else { return nil }
            let selected = conversations.filter(\.selected)
            if !selected.isEmpty {
                // A different title can mean the sidebar changed before the conversation did.
                guard selected.count == 1, selected[0].name == conversationName else { return nil }
                return selected[0]
            }
            // “新对话”也可以是历史会话的标题。仅凭同名行不能确认它已打开。
            guard !hasNewChatTitle else { return nil }
            let matching = conversations.filter { $0.name == conversationName }
            return matching.count == 1 ? matching.first : nil
        }
    }

    private struct Prompt {
        let button: Element
        let container: Element
        let description: String
        let buttonID: String?
        let containerID: String?

        // 保留Gemini按钮上的原文和大小写，快捷键提示不写进日志。
        var label: String {
            description.prefix { !"，,（(⌘".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private struct SentPrompt {
        let key: ConversationKey
        let prompt: Prompt
        var disappeared = false
    }

    private enum Observation: Equatable {
        case empty, changed, sent(String), pending, interrupted
    }

    private enum SwitchResult {
        case confirmed(Window, Conversation)
        case unavailable
        case unconfirmed
        case interrupted
    }

    private let ax: AX
    private let control: ApprovalRunControl
    private let isTrusted: () -> Bool
    private let switchInterval: TimeInterval
    private let retryInterval: TimeInterval
    private let uptime: () -> TimeInterval
    // 只在审批串行队列读写。暂停、切换预览都不能让未确认的点击再次发出。
    private var pending: [ConversationKey: Prompt] = [:]
    // 已从旧容器消失的元素仍可能因界面重绘而短暂回到树中。
    private var recentlySent = [SentPrompt]()
    private var emptyOnce = Set<ConversationKey>()
    private var deferredUntil: [ConversationKey: TimeInterval] = [:]
    private var lastContinuedText: [ConversationKey: String] = [:]
    private var autoContinueCount: [ConversationKey: Int] = [:]
    private var autoContinueLimitLogged = Set<ConversationKey>()
    private var lastAutoContinueAt: [ConversationKey: TimeInterval] = [:]
    private let maxAutoContinue = 3
    private let autoContinueCooldown: TimeInterval = 10
    private var nextTarget = 0
    private(set) var metrics = ApprovalMetrics()
    private var deferredForInput = false
    private var userIsInteracting: Bool {
        guard ax.userIsInteracting else { return false }
        deferredForInput = true
        return true
    }
    private var lastPreview: (generation: UInt64, message: String)?
    var onLog: (LogKind, String, String?) -> Void = { _, _, _ in }
    var onApprove: (Int) -> Void = { _ in }

    init(
        accessibility: AX, control: ApprovalRunControl, isTrusted: @escaping () -> Bool,
        switchInterval: TimeInterval = 0.15, retryInterval: TimeInterval = 0.25,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        ax = accessibility
        self.control = control
        self.isTrusted = isTrusted
        self.switchInterval = switchInterval
        self.retryInterval = retryInterval
        self.uptime = uptime
    }

    static func isApprovalLabel(_ description: String) -> Bool {
        let label = description.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if label == "允许" || label == "allow" { return true }
        if let separator = label.firstIndex(where: { "，,（(".contains($0) }) {
            let button = label[..<separator].trimmingCharacters(in: .whitespaces)
            let suffix = label[label.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            return (button == "允许" || button == "allow") &&
                (suffix.hasPrefix("键盘快捷键") || suffix.hasPrefix("快捷键") || suffix.hasPrefix("keyboard shortcut"))
        }
        if let cmd = label.firstIndex(of: "⌘") {
            let button = label[..<cmd].trimmingCharacters(in: .whitespaces)
            let shortcut = label[cmd...].filter { !$0.isWhitespace }
            return (button == "允许" || button == "allow") && ["⌘↩", "⌘↵", "⌘⏎"].contains(shortcut)
        }
        return false
    }

    static func isContinueLabel(_ description: String) -> Bool {
        let label = description.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if label == "继续" || label == "continue" { return true }
        if let separator = label.firstIndex(where: { "，,（(".contains($0) }) {
            let button = label[..<separator].trimmingCharacters(in: .whitespaces)
            let suffix = label[label.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            return (button == "继续" || button == "continue") &&
                (suffix.hasPrefix("键盘快捷键") || suffix.hasPrefix("快捷键") || suffix.hasPrefix("keyboard shortcut"))
        }
        if let cmd = label.firstIndex(of: "⌘") {
            let button = label[..<cmd].trimmingCharacters(in: .whitespaces)
            let shortcut = label[cmd...].filter { !$0.isWhitespace }
            return (button == "继续" || button == "continue") && ["⌘↩", "⌘↵", "⌘⏎"].contains(shortcut)
        }
        return false
    }

    private func isCurrent(_ session: ApprovalRunControl.Snapshot) -> Bool {
        control.isCurrent(session) && isTrusted() && control.isCurrent(session)
    }

    private func sameConversation(_ lhs: Conversation, _ rhs: Conversation) -> Bool {
        if let lhsID = lhs.identifier, let rhsID = rhs.identifier {
            return lhsID == rhsID && lhs.name == rhs.name
        }
        return ax.sameElement(lhs.element, rhs.element) && lhs.name == rhs.name
    }

    private static func isAttentionStatus(_ status: String) -> Bool {
        let text = status.lowercased()
        // 兼容上游记录的短状态，避免把“无需注意”“输入已完成”识别成待处理。
        if ["注意", "等待", "输入"].contains(text) { return true }
        let english = ["needs attention", "requires attention", "needs input", "requires input", "waiting for input",
                       "waiting for approval", "awaiting approval", "requires approval"]
        if english.contains(text) { return true }
        return ["需要注意", "需要输入", "等待输入", "等待确认", "等待批准", "等待审批", "等待你", "等待您",
                "正在等待输入", "正在等待确认", "正在等待批准", "正在等待审批"]
            .contains { text.hasPrefix($0) }
    }

    private static func isPinnedMarker(_ text: String) -> Bool {
        let marker = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return marker == "已固定" || marker == "pinned"
    }

    private func stripPinnedSuffix(_ raw: String, title: String, restoringName: String?) -> String {
        if title == raw || title == "Gemini - " + raw || restoringName == raw { return raw }
        guard let split = raw.lastIndex(where: { $0 == "，" || $0 == "," }) else { return raw }
        let suffix = String(raw[raw.index(after: split)...])
        guard Self.isPinnedMarker(suffix) else { return raw }
        let stripped = raw[..<split].trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? raw : stripped
    }

    private func parseConversation(_ description: String, title: String, restoringName: String?) -> (String, String)? {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,"))
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // 标题本身可能含引号和逗号。先比完整名称，再处理格式化的“会话名”，状态（含“已固定/pinned”后缀）。
        if title == text || title == "Gemini - " + text || restoringName == text { return (text, "") }
        let unpinnedText = stripPinnedSuffix(text, title: title, restoringName: restoringName)
        if unpinnedText != text,
           title == unpinnedText || title == "Gemini - " + unpinnedText || restoringName == unpinnedText {
            return (unpinnedText, "")
        }
        for (open, close): (Character, Character) in [("“", "”"), ("\"", "\"")] {
            guard text.first == open, let end = text.lastIndex(of: close), end > text.startIndex else { continue }
            let suffix = text[text.index(after: end)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard suffix.isEmpty || suffix.first == "," || suffix.first == "，" else { continue }
            let rawName = String(text[text.index(after: text.startIndex)..<end])
            let name = stripPinnedSuffix(rawName, title: title, restoringName: restoringName)
            guard !name.isEmpty else { return nil }
            return (name, suffix.trimmingCharacters(in: separators))
        }
        // 其余无引号按钮必须有可识别的状态，避免把“更多”等操作当成会话。
        guard let split = text.lastIndex(where: { $0 == "，" || $0 == "," }) else { return nil }
        let rawName = text[..<split].trimmingCharacters(in: .whitespaces)
        let name = stripPinnedSuffix(rawName, title: title, restoringName: restoringName)
        let status = text[text.index(after: split)...].trimmingCharacters(in: separators)
        guard !name.isEmpty, Self.isAttentionStatus(status) else { return nil }
        return (name, status)
    }

    private func findOutline(_ element: Element, depth: Int, session: ApprovalRunControl.Snapshot) -> Element? {
        guard depth <= 25, control.isCurrent(session),
              let role: String = ax.attribute(element, kAXRoleAttribute) else { return nil }
        if role == kAXOutlineRole { return element }
        if role == kAXStaticTextRole || role == kAXImageRole || role == kAXButtonRole { return nil }
        let children: [Element] = ax.attribute(element, kAXChildrenAttribute) ?? []
        for child in children {
            if let outline = findOutline(child, depth: depth + 1, session: session) { return outline }
        }
        return nil
    }

    private func scanSidebar(_ window: Element, title: String, restoringName: String?, session: Session) -> [Conversation]? {
        guard let outline = findOutline(window, depth: 0, session: session) else { return [] }
        let selectedRows: [Element] = ax.attribute(outline, kAXSelectedRowsAttribute) ?? []
        let selectedChildren: [Element] = ax.attribute(outline, kAXSelectedChildrenAttribute) ?? []
        let selectedElements = selectedRows + selectedChildren
        var sawSelection = !selectedElements.isEmpty
        var conversations = [Conversation]()
        func visit(_ element: Element, depth: Int, parentSelected: Bool) {
            guard depth <= 12, control.isCurrent(session),
                  let role: String = ax.attribute(element, kAXRoleAttribute) else { return }
            if role == kAXButtonRole {
                let selected = parentSelected || selectedElements.contains { ax.sameElement($0, element) } ||
                    (ax.attribute(element, kAXSelectedAttribute) as Bool? == true)
                if selected { sawSelection = true }
                guard let description: String = ax.attribute(element, kAXDescriptionAttribute),
                      let (name, status) = parseConversation(description, title: title, restoringName: restoringName)
                else { return }
                let identifier: String? = ax.attribute(element, kAXIdentifierAttribute)
                conversations.append(Conversation(element: element, name: name, status: status,
                                                  selected: selected, identifier: identifier))
                return
            }
            if role == kAXStaticTextRole || role == kAXImageRole { return }
            let selected = parentSelected || (role == kAXRowRole &&
                (selectedElements.contains { ax.sameElement($0, element) } ||
                 (ax.attribute(element, kAXSelectedAttribute) as Bool? == true)))
            if selected { sawSelection = true }
            let children: [Element] = ax.attribute(element, kAXChildrenAttribute) ?? []
            for child in children { visit(child, depth: depth + 1, parentSelected: selected) }
        }
        visit(outline, depth: 0, parentSelected: false)
        // 提供了选中行但无法从中确认会话时，不把它当成隐藏的侧栏。
        if sawSelection && !conversations.contains(where: \.selected) { return nil }
        let identifiers = Dictionary(grouping: conversations.compactMap(\.identifier), by: { $0 })
        for index in conversations.indices {
            if let id = conversations[index].identifier, id.isEmpty || identifiers[id]?.count != 1 {
                conversations[index].identifier = nil
            }
        }
        return conversations
    }

    private func readWindow(
        _ element: Element, includeSidebar: Bool, restoringName: String? = nil, session: ApprovalRunControl.Snapshot
    ) -> Window? {
        guard control.isCurrent(session), let live = ax.mainWindow(), ax.sameElement(live, element) else { return nil }
        guard let title = windowTitle(live) else { return nil }
        let sidebar = includeSidebar ? scanSidebar(live, title: title, restoringName: restoringName, session: session) : []
        if includeSidebar {
            guard windowTitle(live) == title, let check = ax.mainWindow(), ax.sameElement(check, live) else { return nil }
        }
        return Window(element: live, title: title, conversations: sidebar ?? [], unresolvedSelection: sidebar == nil)
    }

    private func windowTitle(_ window: Element) -> String? {
        guard let title: String = ax.attribute(window, kAXTitleAttribute), !title.isEmpty else { return nil }
        return title
    }

    // “允许”也可能出现在无关设置中。优先匹配Gemini的审批快捷键；
    // 没有快捷键时，必须看到同一个请求内的否定按钮。
    private func buttonLabel(_ element: Element) -> String? {
        if let description: String = ax.attribute(element, kAXDescriptionAttribute),
           !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return description
        }
        if let title: String = ax.attribute(element, kAXTitleAttribute),
           !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        return nil
    }

    private func normalizedSiblingButton(_ element: Element) -> String? {
        guard (ax.attribute(element, kAXRoleAttribute) as String?) == kAXButtonRole,
              let text = buttonLabel(element) else { return nil }
        var label = text.prefix { !"，,（(⎋".contains($0) }.trimmingCharacters(in: .whitespaces).lowercased()
        for suffix in [" esc", " escape"] where label.hasSuffix(suffix) {
            label = String(label.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return label
    }

    private func matchesRequest(_ description: String, siblings: [Element], allowContinue: Bool) -> Bool {
        if Self.isApprovalLabel(description) {
            let normalized = description.lowercased().filter { !$0.isWhitespace }
            if normalized.contains("commandreturn") || normalized.contains("commandenter") ||
                normalized.contains("⌘↩") || normalized.contains("⌘↵") || normalized.contains("⌘⏎") {
                return true
            }
            return siblings.contains { sibling in
                guard let label = normalizedSiblingButton(sibling) else { return false }
                return ["拒绝", "不允许", "取消", "deny", "don't allow", "don’t allow", "cancel"].contains(label)
            }
        }
        // Gemini 原生步数上限暂停卡片会成对出现「停止」+「继续」按钮，仅在用户开启自动继续时点击。
        if allowContinue && Self.isContinueLabel(description) {
            return siblings.contains { sibling in
                guard let label = normalizedSiblingButton(sibling) else { return false }
                return ["停止", "取消", "stop", "cancel"].contains(label)
            }
        }
        return false
    }

    private func identifier(_ element: Element) -> String? {
        guard let value: String = ax.attribute(element, kAXIdentifierAttribute), !value.isEmpty else { return nil }
        return value
    }

    private func findPrompt(in window: Window, session: Session) -> Prompt? {
        let viewport = ax.frame(of: window.element)
        func visit(_ parent: Element, depth: Int) -> Prompt? {
            guard depth < 80, control.isCurrent(session),
                  let children: [Element] = ax.attribute(parent, kAXChildrenAttribute) else { return nil }
            for child in children {
                guard control.isCurrent(session) else { return nil }
                guard let role: String = ax.attribute(child, kAXRoleAttribute),
                      role != kAXStaticTextRole, role != kAXImageRole, role != kAXOutlineRole,
                      role != kAXToolbarRole, role != kAXWindowRole else { continue }
                // Gemini可能为可按的审批按钮报告零尺寸，但明确在窗口外的元素不可点击。
                if let viewport, !viewport.isEmpty, let frame = ax.frame(of: child),
                   !frame.isEmpty, !frame.intersects(viewport) { continue }
                if role == kAXButtonRole {
                    guard let description = buttonLabel(child),
                          matchesRequest(description, siblings: children, allowContinue: session.autoContinue),
                          (ax.attribute(child, kAXEnabledAttribute) as Bool?) != false else { continue }
                    if let owner: Element = ax.attribute(child, kAXWindowAttribute),
                       !ax.sameElement(owner, window.element) { continue }
                    return Prompt(button: child, container: parent, description: description,
                                  buttonID: identifier(child), containerID: depth == 0 ? nil : identifier(parent))
                }
                if let prompt = visit(child, depth: depth + 1) { return prompt }
            }
            return nil
        }
        return visit(window.element, depth: 0)
    }

    private func samePrompt(_ a: Prompt, _ b: Prompt) -> Bool {
        ax.sameElement(a.button, b.button) && ax.sameElement(a.container, b.container) &&
            a.description == b.description && a.buttonID == b.buttonID && a.containerID == b.containerID
    }

    private func isNewRequest(_ candidate: Prompt, after previous: Prompt) -> Bool {
        if let id = candidate.containerID, let old = previous.containerID { return id != old }
        if let id = candidate.buttonID, let old = previous.buttonID { return id != old }
        // 没有稳定标识时，同一个按钮在重绘后可能有新的AX引用，等到观察到它消失。
        return false
    }

    private func stillSelected(_ window: Window, _ expected: Conversation?, background: Bool, session: Session) -> Bool {
        guard let current = readWindow(window.element, includeSidebar: true, session: session),
              !current.unresolvedSelection, current.title == window.title else { return false }
        guard let expected else { return current.conversations.isEmpty }
        guard let selection = current.selection else { return false }
        return sameConversation(selection, expected) && (!background || selection.needsAttention)
    }

    private func observeEmpty(
        _ window: Window, key: ConversationKey, expected: Conversation?, session: Session
    ) -> Observation {
        guard pending[key] != nil || recentlySent.contains(where: { $0.key == key && !$0.disappeared }) else {
            return .empty
        }
        // 请求卡片可能整体被销毁，继续读原容器永远只会得到nil。
        // 在两轮独立扫描里核对当前窗口、会话和正文。确认中间有过空档后，
        // 新卡片可以复用标识，但原按钮回到树中仍不能再次点击。
        guard isCurrent(session), stillSelected(window, expected, background: false, session: session),
              (ax.attribute(window.element, kAXChildrenAttribute) as [Element]?) != nil,
              findPrompt(in: window, session: session) == nil,
              windowTitle(window.element) == window.title, isCurrent(session) else {
            emptyOnce.remove(key)
            return .changed
        }
        if !emptyOnce.insert(key).inserted {
            pending[key] = nil
            for i in recentlySent.indices where recentlySent[i].key == key {
                recentlySent[i].disappeared = true
            }
            emptyOnce.remove(key)
        }
        return pending[key] == nil ? .empty : .pending
    }

    private func processPrompt(
        _ prompt: Prompt?, in window: Window, expected: Conversation?, background: Bool,
        session: Session
    ) -> Observation {
        let key = expected?.key ?? ConversationKey(name: window.conversationName, identifier: nil)
        guard let prompt else {
            return observeEmpty(window, key: key, expected: expected, session: session)
        }

        emptyOnce.remove(key)
        if let previous = pending[key], !isNewRequest(prompt, after: previous) { return .pending }
        if recentlySent.contains(where: { item in
            if ax.sameElement(item.prompt.button, prompt.button) {
                return !isNewRequest(prompt, after: item.prompt)
            }
            return item.key == key && !item.disappeared &&
                prompt.containerID != nil && item.prompt.containerID == prompt.containerID
        }) { return .pending }
        guard !session.previewOnly, isCurrent(session),
              stillSelected(window, expected, background: background, session: session),
              let fresh = findPrompt(in: window, session: session), samePrompt(prompt, fresh),
              let live = ax.mainWindow(), ax.sameElement(live, window.element),
              windowTitle(live) == window.title,
              let siblings: [Element] = ax.attribute(fresh.container, kAXChildrenAttribute),
              siblings.contains(where: { ax.sameElement($0, fresh.button) }),
              identifier(fresh.button) == fresh.buttonID,
              ax.sameElement(fresh.container, live) || identifier(fresh.container) == fresh.containerID,
              (ax.attribute(fresh.button, kAXRoleAttribute) as String?) == kAXButtonRole,
              (ax.attribute(fresh.button, kAXEnabledAttribute) as Bool?) != false,
              buttonLabel(fresh.button) == fresh.description,
              isCurrent(session) else { return .changed }
        if background && userIsInteracting { return .interrupted }
        guard control.isCurrent(session) else { return .interrupted }
        // AX超时不代表Gemini没有收到这次操作。记录意图，后续各轮只观察该请求。
        pending[key] = fresh
        recentlySent.append(SentPrompt(key: key, prompt: fresh))
        if recentlySent.count > 64 { emptyOnce.remove(recentlySent.removeFirst().key) }
        let result = ax.press(fresh.button)
        guard result == .success else {
            onLog(.warning, L("点击结果未确认，已停止重试 (err=%lld)", Int64(result.rawValue)), nil)
            return .pending
        }
        onApprove(1)
        let message = background ? L("后台对话 · 已点击「%@」", fresh.label) : L("当前对话 · 已点击「%@」", fresh.label)
        onLog(background ? .background : .foreground, message, nil)
        guard let children: [Element] = ax.attribute(fresh.container, kAXChildrenAttribute),
              !children.contains(where: { ax.sameElement($0, fresh.button) }) else {
            onLog(.warning, L("已发送点击，等待请求更新，不会重复点击"), nil)
            return .pending
        }
        pending[key] = nil
        return .sent(message)
    }

    private func observeBackground(
        _ window: Window, selection: Conversation, previousPrompt: inout Prompt?, session: Session
    ) -> Observation {
        for attempt in 0..<3 {
            if attempt > 0 && !control.wait(retryInterval, for: session) { return .interrupted }
            guard isCurrent(session), !userIsInteracting else { return .interrupted }
            guard let live = ax.mainWindow(), ax.sameElement(live, window.element),
                  windowTitle(live) == window.title else { return .changed }
            guard let prompt = findPrompt(in: window, session: session) else { continue }
            // 侧栏和标题可能先于正文完成切换，不能点击上一会话残留的按钮。
            if let old = previousPrompt,
               ax.sameElement(prompt.button, old.button) ||
                (prompt.containerID != nil && prompt.containerID == old.containerID) { continue }
            previousPrompt = prompt
            guard control.wait(switchInterval, for: session) else { return .interrupted }
            return processPrompt(prompt, in: window, expected: selection, background: true, session: session)
        }
        return processPrompt(nil, in: window, expected: selection, background: true, session: session)
    }

    private func switchConversation(
        from previous: Conversation, to target: Conversation, in element: Element,
        restoring: Bool = false, session: Session
    ) -> SwitchResult {
        guard !session.previewOnly, !userIsInteracting else { return .interrupted }
        let restoringName = restoring ? target.name : nil
        guard let live = readWindow(element, includeSidebar: true, restoringName: restoringName, session: session),
              let current = live.selection, sameConversation(current, previous),
              let destination = live.conversations.first(where: { sameConversation($0, target) }),
              restoring || destination.needsAttention,
              (ax.attribute(destination.element, kAXRoleAttribute) as String?) == kAXButtonRole,
              (ax.attribute(destination.element, kAXEnabledAttribute) as Bool?) != false,
              let description: String = ax.attribute(destination.element, kAXDescriptionAttribute),
              let (name, status) = parseConversation(description, title: live.title, restoringName: restoringName),
              name == destination.name, restoring || Self.isAttentionStatus(status),
              isCurrent(session) else { return .unavailable }
        guard !userIsInteracting, isCurrent(session) else { return .interrupted }
        let result = ax.press(destination.element)
        guard result == .success else {
            onLog(.warning, L("切换对话失败 (err=%lld)", Int64(result.rawValue)), nil)
            switch result {
            case .actionUnsupported, .notImplemented, .illegalArgument, .invalidUIElement: return .unavailable
            // A timeout does not prove the application will never process the action.
            default: return .unconfirmed
            }
        }
        // Wait for the target to be selected and its title to agree before reading the conversation.
        let deadline = ProcessInfo.processInfo.systemUptime + switchInterval * 10
        for attempt in 0..<10 {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if attempt > 0 && switchInterval > 0 && remaining <= 0 { break }
            guard control.wait(min(switchInterval, max(0, remaining)), for: session), isTrusted() else {
                return .unconfirmed
            }
            guard !userIsInteracting else { return .interrupted }
            // Skip the sidebar traversal while the title still identifies the previous conversation.
            if previous.name != destination.name,
               let live = readWindow(element, includeSidebar: false, session: session),
               live.conversationName == previous.name { continue }
            guard let live = readWindow(element, includeSidebar: true, session: session),
                  let selection = live.selection else { continue }
            if sameConversation(selection, destination) { return .confirmed(live, selection) }
            if !sameConversation(selection, previous) { return .unconfirmed }
        }
        onLog(.warning, L("未确认已切换对话，跳过本轮后台审批"), nil)
        return .unconfirmed
    }

    private static func stripBacktickSpans(_ text: String) -> String {
        var result = ""
        var inside = false
        for ch in text {
            if ch == "`" {
                inside.toggle()
                continue
            }
            if !inside { result.append(ch) }
        }
        return result
    }

    static func shouldAutoContinue(tailText: String, lastBlock: String) -> Bool {
        let trimmedLast = lastBlock.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmedLast == "继续" || trimmedLast == "continue" { return false }
        let text = stripBacktickSpans(tailText).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return false }
        let explicitPhrases = [
            "回复“继续”", "回复\"继续\"", "回复「继续」", "回复『继续』",
            "输入“继续”", "输入\"继续\"", "发送“继续”", "发送\"继续\"",
            "说“继续”", "说\"继续\"",
            "reply \"continue\"", "reply 'continue'", "say \"continue\"", "type \"continue\""
        ]
        if explicitPhrases.contains(where: { text.contains($0) }) { return true }
        let limitCues = [
            "步数上限", "步数限制", "步骤上限", "达到步数", "单轮步数",
            "step limit", "turn limit", "tool call limit", "max steps", "maximum steps"
        ]
        let pauseCues = [
            "暂停", "中断", "受限", "已达", "达到", "触发", "超出",
            "paused", "stopped", "reached", "hit", "exceeded"
        ]
        let actionCues = [
            "回复继续", "回复「继续", "回复“继续", "请继续", "可以继续", "即可继续", "继续完成",
            "to continue", "to resume", "reply continue"
        ]
        return limitCues.contains(where: { text.contains($0) }) &&
            pauseCues.contains(where: { text.contains($0) }) &&
            actionCues.contains(where: { text.contains($0) })
    }

    private static func isStopButtonLabel(_ text: String) -> Bool {
        let label = text.prefix { !"，,（(".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["停止", "停止回复", "停止生成", "stop", "stop response", "stop generating"].contains(label)
    }

    private static func isSendButtonLabel(_ text: String) -> Bool {
        let label = text.prefix { !"，,（(".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["发送", "发送消息", "提交", "send", "send message", "submit"].contains(label)
    }

    private static func isBackupBanner(_ text: String) -> Bool {
        text.contains("已为本次任务备份关联文件夹中的文件") || text.contains("Files in connected folders were backed up")
    }

    private struct AutoContinueContext {
        let composer: Element
        let composerText: String
        let isGenerating: Bool
        let tailText: String
        let lastBlock: String
    }

    private func scanAutoContinueContext(in window: Window, session: Session) -> AutoContinueContext? {
        let viewport = ax.frame(of: window.element)
        var composer: (element: Element, text: String, y: CGFloat)?
        var isGenerating = false
        var messages: [(text: String, y: CGFloat, order: Int)] = []
        var order = 0
        func visit(_ parent: Element, depth: Int) {
            guard depth < 80, control.isCurrent(session),
                  let children: [Element] = ax.attribute(parent, kAXChildrenAttribute) else { return }
            let hasContinueSibling = children.contains { sibling in
                guard (ax.attribute(sibling, kAXRoleAttribute) as String?) == kAXButtonRole,
                      let label = buttonLabel(sibling) else { return false }
                return Self.isContinueLabel(label)
            }
            for child in children {
                guard control.isCurrent(session) else { return }
                guard let role: String = ax.attribute(child, kAXRoleAttribute),
                      role != kAXOutlineRole, role != kAXToolbarRole, role != kAXWindowRole, role != kAXImageRole else { continue }
                let frame = ax.frame(of: child)
                if let viewport, !viewport.isEmpty, let frame, !frame.isEmpty, !frame.intersects(viewport) { continue }
                if role == kAXButtonRole {
                    if !hasContinueSibling,
                       (ax.attribute(child, kAXEnabledAttribute) as Bool?) != false,
                       let label = buttonLabel(child), Self.isStopButtonLabel(label) {
                        isGenerating = true
                    }
                    continue
                }
                if role == kAXTextAreaRole || role == kAXTextFieldRole {
                    let value = (ax.attribute(child, kAXValueAttribute) as String?) ?? ""
                    if role == kAXTextAreaRole && ax.isAttributeSettable(child, kAXValueAttribute) &&
                        (ax.attribute(child, kAXEnabledAttribute) as Bool?) != false {
                        let y = frame?.minY ?? CGFloat.greatestFiniteMagnitude
                        if composer == nil || y >= composer!.y {
                            composer = (child, value, y)
                        }
                    } else {
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !Self.isBackupBanner(trimmed) && trimmed != "\u{FFFC}" {
                            messages.append((trimmed, frame?.minY ?? CGFloat(order), order))
                            order += 1
                        }
                    }
                    continue
                }
                if role == kAXStaticTextRole {
                    let value = ((ax.attribute(child, kAXValueAttribute) as String?) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty && !Self.isBackupBanner(value) && value != "\u{FFFC}" {
                        messages.append((value, frame?.minY ?? CGFloat(order), order))
                        order += 1
                    }
                    continue
                }
                visit(child, depth: depth + 1)
            }
        }
        visit(window.element, depth: 0)
        guard let composer else { return nil }
        let sorted = messages.sorted { a, b in a.y != b.y ? a.y < b.y : a.order < b.order }
        let recent = sorted.suffix(3).map(\.text)
        return AutoContinueContext(
            composer: composer.element, composerText: composer.text, isGenerating: isGenerating,
            tailText: recent.joined(separator: "\n"), lastBlock: recent.last ?? ""
        )
    }

    private func findSendButton(in window: Window, session: Session) -> Element? {
        let viewport = ax.frame(of: window.element)
        var byLabel: Element?
        func visit(_ parent: Element, depth: Int) -> Element? {
            guard depth < 80, control.isCurrent(session),
                  let children: [Element] = ax.attribute(parent, kAXChildrenAttribute) else { return nil }
            for child in children {
                guard control.isCurrent(session) else { return nil }
                guard let role: String = ax.attribute(child, kAXRoleAttribute),
                      role != kAXOutlineRole, role != kAXToolbarRole, role != kAXWindowRole,
                      role != kAXStaticTextRole, role != kAXImageRole else { continue }
                if let viewport, !viewport.isEmpty, let frame = ax.frame(of: child),
                   !frame.isEmpty, !frame.intersects(viewport) { continue }
                if role == kAXButtonRole {
                    if (ax.attribute(child, kAXEnabledAttribute) as Bool?) != false {
                        if identifier(child) == "send_button" { return child }
                        if byLabel == nil, let label = buttonLabel(child), Self.isSendButtonLabel(label) {
                            byLabel = child
                        }
                    }
                    continue
                }
                if let found = visit(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return visit(window.element, depth: 0) ?? byLabel
    }

    private func processAutoContinue(in window: Window, expected: Conversation?, session: Session) -> Observation {
        guard session.autoContinue, !session.previewOnly, isCurrent(session) else { return .empty }
        let key = expected?.key ?? ConversationKey(name: window.conversationName, identifier: nil)
        guard let ctx = scanAutoContinueContext(in: window, session: session) else { return .empty }
        if ctx.isGenerating { return .empty }
        let matched = Self.shouldAutoContinue(tailText: ctx.tailText, lastBlock: ctx.lastBlock)
        if !matched {
            // 收到正常新回复后，自动重置连续自动继续计数。
            if !ctx.tailText.isEmpty && lastContinuedText[key] != ctx.tailText {
                autoContinueCount[key] = 0
                autoContinueLimitLogged.remove(key)
            }
            return .empty
        }
        if lastContinuedText[key] == ctx.tailText { return .empty }
        if !ctx.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        if userIsInteracting { return .interrupted }
        let now = uptime()
        if let lastTime = lastAutoContinueAt[key], now - lastTime < autoContinueCooldown { return .empty }
        let used = autoContinueCount[key] ?? 0
        if used >= maxAutoContinue {
            if autoContinueLimitLogged.insert(key).inserted {
                onLog(.warning, L("当前对话 · 已达连续自动继续上限（%lld次），请手动确认", Int64(maxAutoContinue)), nil)
            }
            return .empty
        }
        guard stillSelected(window, expected, background: false, session: session),
              findPrompt(in: window, session: session) == nil,
              !userIsInteracting, isCurrent(session) else { return .changed }
        lastContinuedText[key] = ctx.tailText
        lastAutoContinueAt[key] = now
        _ = ax.setAttribute(ctx.composer, kAXFocusedAttribute, kCFBooleanTrue)
        guard ax.setAttribute(ctx.composer, kAXValueAttribute, "继续" as NSString) == .success else {
            onLog(.warning, L("当前对话 · 自动继续发送失败，已暂停该条重试"), nil)
            return .empty
        }
        guard control.wait(switchInterval, for: session), isCurrent(session) else { return .interrupted }
        var sent = false
        if let sendButton = findSendButton(in: window, session: session) {
            sent = ax.press(sendButton) == .success
        } else {
            sent = ax.sendReturn(to: ctx.composer)
        }
        guard sent else {
            onLog(.warning, L("当前对话 · 自动继续发送失败，已暂停该条重试"), nil)
            return .empty
        }
        let nextCount = used + 1
        autoContinueCount[key] = nextCount
        let message = L("当前对话 · 已自动回复「继续」（%lld/%lld）", Int64(nextCount), Int64(maxAutoContinue))
        onLog(.foreground, message, nil)
        return .sent(message)
    }

    private func preview(window: Window, prompt: Prompt?, targets: [Conversation], session: Session) -> CycleResult {
        var message: String
        if let prompt {
            message = L("当前对话匹配「%@」", prompt.label)
        } else if session.autoContinue,
                  let ctx = scanAutoContinueContext(in: window, session: session),
                  !ctx.isGenerating,
                  ctx.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  Self.shouldAutoContinue(tailText: ctx.tailText, lastBlock: ctx.lastBlock) {
            message = L("当前对话可自动继续")
        } else {
            message = L("当前未发现审批按钮")
        }
        if !targets.isEmpty { message = L("%@ · 后台%lld项待查看", message, Int64(targets.count)) }
        let detail = L("仅预览 · %@ · %@", window.conversationName, message)
        if control.isCurrent(session), lastPreview?.generation != session.generation || lastPreview?.message != detail {
            onLog(.preview, detail, "")
            lastPreview = (session.generation, detail)
        }
        return (message, true, .preview)
    }

    private func nextBatch(_ targets: [Conversation]) -> [Conversation] {
        let now = uptime()
        deferredUntil = deferredUntil.filter { $0.value > now }
        var batch = [Conversation]()
        for _ in targets.indices {
            let candidate = targets[nextTarget % targets.count]
            nextTarget = (nextTarget + 1) % targets.count
            if deferredUntil[candidate.key] != nil { continue }
            batch.append(candidate)
            if batch.count == 2 { break }
        }
        return batch
    }

    private func cycleStatus(_ session: Session) -> CycleResult {
        guard control.isCurrent(session) else { return (L("审批已暂停"), false, .paused) }
        guard isTrusted() else { return (L("需要辅助功能权限"), false, .permissionRequired) }
        guard ax.connect() else { return (L("启动Gemini后会继续检查"), false, .waitingForApp) }
        guard let element = ax.mainWindow(),
              let start = readWindow(element, includeSidebar: true, session: session),
              !start.conversationName.isEmpty else { return (L("请在Gemini打开对话窗口"), true, .waitingForWindow) }
        guard (ax.attribute(element, kAXRoleAttribute) as String?) == kAXWindowRole,
              (ax.attribute(element, kAXChildrenAttribute) as [Element]?) != nil else {
            return (L("无法读取窗口内容"), true, .limited)
        }
        let origin = start.selection
        // 新建页可能仍显示历史会话。只识别已知的完整标题，且不能有选中行或同名会话。
        if start.isNewChatPage {
            return (L("请在Gemini打开对话"), true, .waitingForWindow)
        }
        guard !start.unresolvedSelection, origin != nil || start.conversations.isEmpty else {
            return (L("无法确认当前对话"), true, .limited)
        }
        let names = Dictionary(grouping: start.conversations, by: \.name)
        let targets = start.conversations.filter { candidate in
            guard session.autoSwitchBackground, let origin, candidate.needsAttention,
                  !sameConversation(candidate, origin) else { return false }
            return origin.selected || names[candidate.name]?.count == 1
        }
        let prompt = findPrompt(in: start, session: session)
        if session.previewOnly { return preview(window: start, prompt: prompt, targets: targets, session: session) }
        lastPreview = nil
        let waiting: CycleResult = (L("上次点击待确认，已停止重试"), true, .unconfirmed)
        let changed: CycleResult = (L("对话或请求已变化，等待重查"), true, .limited)
        let busy: CycleResult = (L("正在操作Gemini，暂缓切换"), true, .limited)
        let scope = session.autoSwitchBackground ? L("监视当前对话，空闲时检查后台") : L("只处理当前对话")
        var status: CycleResult = (scope, true, .monitoring)
        switch processPrompt(prompt, in: start, expected: origin, background: false, session: session) {
        case .changed: return changed
        case .pending: return waiting
        case .sent(let message): status = (message, true, .monitoring)
        case .interrupted: return busy
        case .empty:
            if session.autoContinue && prompt == nil {
                switch processAutoContinue(in: start, expected: origin, session: session) {
                case .changed: return changed
                case .interrupted: return busy
                case .sent(let message): status = (message, true, .monitoring)
                case .empty, .pending: break
                }
            }
        }

        guard session.autoSwitchBackground, isCurrent(session) else { return status }
        guard let origin else { return (L("未识别侧栏，仅监视当前对话"), true, .limited) }
        if !targets.isEmpty && userIsInteracting { return busy }
        var last = origin
        var previousPrompt = prompt
        for target in nextBatch(targets) {
            let window: Window
            let selection: Conversation
            switch switchConversation(from: last, to: target, in: element, session: session) {
            case .confirmed(let confirmedWindow, let confirmedSelection):
                window = confirmedWindow
                selection = confirmedSelection
            case .unavailable:
                guard let current = readWindow(element, includeSidebar: true, session: session)?.selection,
                      sameConversation(current, last) else { return changed }
                deferredUntil[target.key] = uptime() + 10
                status = (L("后台对话不可用，稍后重查"), true, .limited)
                continue
            case .interrupted: return busy
            case .unconfirmed: return (L("后台切换未确认"), true, .limited)
            }
            last = selection
            metrics.backgroundVisits += 1
            let observation = observeBackground(window, selection: selection,
                                                previousPrompt: &previousPrompt, session: session)
            switch observation {
            case .empty, .pending:
                // “需要注意”未必表示有审批请求。短暂退避，避免每轮切入、切回。
                deferredUntil[target.key] = uptime() + 10
                if observation == .pending { status = waiting }
                else { metrics.noMatchVisits += 1 }
            case .interrupted: return busy
            case .changed: status = changed
            case .sent(let message): status = (message, true, .monitoring)
            }
            if observation == .changed || observation == .pending { break }
        }
        if !sameConversation(origin, last) {
            switch switchConversation(from: last, to: origin, in: element, restoring: true, session: session) {
            case .confirmed: break
            case .interrupted: return busy
            case .unconfirmed, .unavailable: return (L("未能确认切回原对话"), true, .limited)
            }
        }
        if targets.contains(where: { pending[$0.key] != nil }) { return waiting }
        return status
    }

    func cycle(_ session: ApprovalRunControl.Snapshot) -> CycleResult {
        let started = uptime()
        deferredForInput = false
        let result = cycleStatus(session)
        metrics.lastCycleMilliseconds = Int((max(0, uptime() - started) * 1000).rounded())
        if deferredForInput { metrics.inputDeferrals += 1 }
        guard control.isCurrent(session) else { return (L("审批已暂停"), result.connected, .paused) }
        guard isTrusted() else { return (L("需要辅助功能权限"), result.connected, .permissionRequired) }
        return result
    }
}
