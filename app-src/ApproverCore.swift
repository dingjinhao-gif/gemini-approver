import ApplicationServices
import Cocoa

enum LogKind {
    case foreground, background, warning, system, bridge
}

func findGemini() -> pid_t? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.GeminiMacOS")
        .first?.processIdentifier
}

enum ApprovalAvailability: Equatable {
    case geminiNotRunning
    case waitingForWindow
    case windowAvailable
}

protocol ApprovalAccessibility {
    associatedtype Element

    func connect() -> Bool
    func mainWindow() -> Element?
    func attribute<T>(_ element: Element, _ name: String) -> T?
    func frame(of element: Element) -> CGRect?
    func sameElement(_ lhs: Element, _ rhs: Element) -> Bool
    func press(_ element: Element) -> AXError
}

final class GeminiAccessibility: ApprovalAccessibility {
    private var pid: pid_t?
    private var application: AXUIElement?

    init() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 5)
    }

    func connect() -> Bool {
        guard let found = findGemini() else {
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
}

final class ApprovalRunControl {
    struct Snapshot {
        fileprivate let generation: UInt64
        let autoSwitchBackground: Bool
    }

    private let condition = NSCondition()
    private var generation: UInt64 = 0
    private var running: Bool
    private var autoSwitchBackground: Bool

    init(running: Bool = false, autoSwitchBackground: Bool = true) {
        self.running = running
        self.autoSwitchBackground = autoSwitchBackground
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

    private func invalidate() {
        generation &+= 1
        condition.broadcast()
    }

    func snapshot() -> Snapshot? {
        condition.lock()
        defer { condition.unlock() }
        guard running else { return nil }
        return Snapshot(generation: generation, autoSwitchBackground: autoSwitchBackground)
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

    private struct Conversation {
        let element: Element
        let name: String
        let status: String
        let selected: Bool
        var identifier: String?

        var needsAttention: Bool {
            status.contains("注意") || status.contains("等待") || status.contains("输入")
        }
    }

    private struct Window {
        let element: Element
        let title: String?
        let conversations: [Conversation]

        var conversationName: String? {
            guard let title else { return nil }
            let prefix = "Gemini - "
            return title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
        }

        var selection: Conversation? {
            let selected = conversations.filter(\.selected)
            if !selected.isEmpty {
                // A different title can mean the sidebar changed before the conversation did.
                guard selected.count == 1, selected[0].name == conversationName else { return nil }
                return selected[0]
            }
            guard let name = conversationName else { return nil }
            let matching = conversations.filter { $0.name == name }
            return matching.count == 1 ? matching.first : nil
        }
    }

    private enum SwitchResult {
        case confirmed(Window, Conversation)
        case unavailable
        case unconfirmed
    }

    private let ax: AX
    private let control: ApprovalRunControl
    private let isTrusted: () -> Bool
    private let switchInterval: TimeInterval
    private let retryInterval: TimeInterval
    var onLog: (LogKind, String, String?) -> Void = { _, _, _ in }
    var onApprove: (Int) -> Void = { _ in }

    init(
        accessibility: AX, control: ApprovalRunControl, isTrusted: @escaping () -> Bool,
        switchInterval: TimeInterval = 0.15, retryInterval: TimeInterval = 1
    ) {
        ax = accessibility
        self.control = control
        self.isTrusted = isTrusted
        self.switchInterval = switchInterval
        self.retryInterval = retryInterval
    }

    static func isApprovalLabel(_ description: String) -> Bool {
        let label = description.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if label == "允许" || label == "allow" { return true }
        guard let separator = label.firstIndex(where: { "，,（(".contains($0) }) else { return false }
        let button = label[..<separator].trimmingCharacters(in: .whitespaces)
        let suffix = label[label.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        return (button == "允许" || button == "allow") &&
            (suffix.hasPrefix("键盘快捷键") || suffix.hasPrefix("快捷键") || suffix.hasPrefix("keyboard shortcut"))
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

    private func parseConversation(_ description: String) -> (String, String)? {
        guard let start = description.firstIndex(of: "“"), let end = description.lastIndex(of: "”"),
              start < end else { return nil }
        let name = String(description[description.index(after: start)..<end])
        guard !name.isEmpty else { return nil }
        let status = description[description.index(after: end)...]
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,")))
        return (name, status)
    }

    private func findOutline(_ element: Element, depth: Int, session: ApprovalRunControl.Snapshot) -> Element? {
        guard depth <= 25, control.isCurrent(session),
              let role: String = ax.attribute(element, kAXRoleAttribute) else { return nil }
        if role == kAXOutlineRole { return element }
        if role == kAXStaticTextRole || role == kAXImageRole { return nil }
        if role == kAXScrollAreaRole, let frame = ax.frame(of: element), frame.width > 300 { return nil }
        let children: [Element] = ax.attribute(element, kAXChildrenAttribute) ?? []
        for child in children {
            if let outline = findOutline(child, depth: depth + 1, session: session) { return outline }
        }
        return nil
    }

    private func scanSidebar(_ window: Element, session: ApprovalRunControl.Snapshot) -> [Conversation] {
        guard let outline = findOutline(window, depth: 0, session: session) else { return [] }
        let selectedRows: [Element] = ax.attribute(outline, kAXSelectedRowsAttribute) ?? []
        let selectedChildren: [Element] = ax.attribute(outline, kAXSelectedChildrenAttribute) ?? []
        let selectedElements = selectedRows + selectedChildren
        var conversations = [Conversation]()
        func visit(_ element: Element, depth: Int, parentSelected: Bool) {
            guard depth <= 12, control.isCurrent(session),
                  let role: String = ax.attribute(element, kAXRoleAttribute) else { return }
            if role == kAXButtonRole {
                guard let description: String = ax.attribute(element, kAXDescriptionAttribute),
                      let (name, status) = parseConversation(description) else { return }
                let selected = parentSelected || selectedElements.contains { ax.sameElement($0, element) } ||
                    (ax.attribute(element, kAXSelectedAttribute) as Bool? == true)
                let identifier: String? = ax.attribute(element, kAXIdentifierAttribute)
                conversations.append(Conversation(element: element, name: name, status: status,
                                                  selected: selected, identifier: identifier))
                return
            }
            if role == kAXStaticTextRole || role == kAXImageRole { return }
            let selected = parentSelected || (role == kAXRowRole &&
                (selectedElements.contains { ax.sameElement($0, element) } ||
                 (ax.attribute(element, kAXSelectedAttribute) as Bool? == true)))
            let children: [Element] = ax.attribute(element, kAXChildrenAttribute) ?? []
            for child in children { visit(child, depth: depth + 1, parentSelected: selected) }
        }
        visit(outline, depth: 0, parentSelected: false)
        let identifiers = Dictionary(grouping: conversations.compactMap(\.identifier), by: { $0 })
        for index in conversations.indices {
            if let id = conversations[index].identifier, id.isEmpty || identifiers[id]?.count != 1 {
                conversations[index].identifier = nil
            }
        }
        return conversations
    }

    private func readWindow(
        _ element: Element, includeSidebar: Bool, session: ApprovalRunControl.Snapshot
    ) -> Window? {
        guard control.isCurrent(session), let live = ax.mainWindow(), ax.sameElement(live, element) else { return nil }
        let title = windowTitle(live)
        let sidebar = includeSidebar ? scanSidebar(live, session: session) : []
        if includeSidebar {
            guard windowTitle(live) == title, let check = ax.mainWindow(), ax.sameElement(check, live) else { return nil }
        }
        return Window(element: live, title: title, conversations: sidebar)
    }

    private func windowTitle(_ window: Element) -> String? {
        guard let title: String = ax.attribute(window, kAXTitleAttribute), !title.isEmpty else { return nil }
        return title
    }

    private func clickApprovals(
        in window: Window, expected: Conversation?, prune: Bool, kind: LogKind,
        session: ApprovalRunControl.Snapshot
    ) -> Int {
        let viewport: CGRect? = prune ? ax.frame(of: window.element) : nil
        var changed = false
        func visit(_ element: Element, depth: Int) -> Int {
            guard !changed, depth <= 80, control.isCurrent(session) else { return 0 }
            let role: String = ax.attribute(element, kAXRoleAttribute) ?? ""
            if role == kAXStaticTextRole || role == kAXImageRole { return 0 }
            if role == kAXButtonRole {
                guard let description: String = ax.attribute(element, kAXDescriptionAttribute),
                      Self.isApprovalLabel(description) else { return 0 }
                guard let current = readWindow(window.element, includeSidebar: expected != nil, session: session),
                      current.title == window.title,
                      expected.map({ target in current.selection.map { sameConversation(target, $0) } ?? false }) ?? true
                else {
                    changed = true
                    return 0
                }
                guard isCurrent(session) else { return 0 }
                let result = ax.press(element)
                guard result == .success else {
                    onLog(.warning, "点击「允许」失败 (err=\(result.rawValue))", nil)
                    return 0
                }
                onApprove(1)
                let message = kind == .foreground ? "前台对话 · 自动点击「允许」" : ""
                onLog(kind, message, "点击允许 \(description)")
                return 1
            }
            if let viewport, !viewport.isEmpty, depth > 0, role != kAXWindowRole,
               let frame = ax.frame(of: element), !frame.isEmpty, !frame.intersects(viewport) { return 0 }
            let children: [Element] = ax.attribute(element, kAXChildrenAttribute) ?? []
            var count = 0
            for child in children where !changed && control.isCurrent(session) {
                count += visit(child, depth: depth + 1)
            }
            return count
        }
        return visit(window.element, depth: 0)
    }

    private func switchConversation(
        from previous: Conversation, to target: Conversation, in element: Element,
        session: ApprovalRunControl.Snapshot
    ) -> SwitchResult {
        guard let live = readWindow(element, includeSidebar: true, session: session),
              let current = live.selection, sameConversation(current, previous),
              let destination = live.conversations.first(where: { sameConversation($0, target) }),
              isCurrent(session) else { return .unavailable }
        let result = ax.press(destination.element)
        guard result == .success else {
            onLog(.warning, "切换到「\(target.name)」失败 (err=\(result.rawValue))", nil)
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
            // Skip the sidebar traversal while the title still identifies the previous conversation.
            if previous.name != destination.name,
               let live = readWindow(element, includeSidebar: false, session: session),
               live.conversationName == previous.name { continue }
            guard let live = readWindow(element, includeSidebar: true, session: session),
                  let selection = live.selection else { continue }
            if sameConversation(selection, destination) { return .confirmed(live, selection) }
            if !sameConversation(selection, previous) { return .unconfirmed }
        }
        onLog(.warning, "未确认已切换到「\(target.name)」，跳过本轮后台审批", nil)
        return .unconfirmed
    }

    func cycle(_ session: ApprovalRunControl.Snapshot) -> (status: String, availability: ApprovalAvailability) {
        guard control.isCurrent(session), ax.connect() else { return ("Gemini 未运行", .geminiNotRunning) }
        guard let element = ax.mainWindow(),
              let start = readWindow(element, includeSidebar: session.autoSwitchBackground, session: session)
        else { return ("无窗口", .waitingForWindow) }
        let origin = start.selection
        // Duplicate names without a selected AX element do not give us a verified identity.
        let unconfirmed = origin == nil &&
            (start.conversations.contains(where: \.selected) ||
             start.conversations.filter { $0.name == start.conversationName }.count > 1)
        let foreground = unconfirmed ? 0 : clickApprovals(
            in: start, expected: origin, prune: origin?.needsAttention != true, kind: .foreground, session: session
        )
        var status = foreground == 0 ? "监视中" : "已批准 \(foreground) 项"
        guard let origin, session.autoSwitchBackground, isCurrent(session) else { return (status, .windowAvailable) }
        var last = origin
        for target in start.conversations where target.needsAttention && !sameConversation(target, origin) {
            // An exact but shared title can only be confirmed while AX exposes a real selection.
            let hasDuplicateTitle = start.conversations.filter { $0.name == target.name }.count > 1
            if hasDuplicateTitle && !origin.selected { continue }
            let window: Window
            let selection: Conversation
            switch switchConversation(from: last, to: target, in: element, session: session) {
            case .confirmed(let confirmedWindow, let confirmedSelection):
                window = confirmedWindow
                selection = confirmedSelection
            case .unavailable:
                guard let current = readWindow(element, includeSidebar: true, session: session)?.selection,
                      sameConversation(current, last) else { return (status, .windowAvailable) }
                continue
            case .unconfirmed:
                return (status, .windowAvailable)
            }
            last = selection
            var total = 0
            for attempt in 0..<3 {
                if attempt > 0 && !control.wait(retryInterval, for: session) { break }
                let count = clickApprovals(in: window, expected: selection, prune: false,
                                           kind: .background, session: session)
                total += count
                if count == 0 { break }
            }
            if total > 0 {
                onLog(.background, "后台「\(target.name)」批准 \(total) 项", nil)
                status = "已批准·\(target.name)"
            }
        }
        if !sameConversation(origin, last),
           case .confirmed = switchConversation(from: last, to: origin, in: element, session: session) {
            onLog(.background, "", "切回「\(origin.name)」")
        }
        return (status, .windowAvailable)
    }
}
