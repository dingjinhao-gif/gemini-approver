import Cocoa

enum ToolError: Error {
    case usage(String)
    case failure(String, details: [String: any Sendable] = [:], stdout: Bool = false)
}

struct Options {
    var values: [String: String] = [:]
    var flags: Set<String> = []

    init(_ args: [String], values allowedValues: Set<String> = [], flags allowedFlags: Set<String> = []) throws {
        var arguments = args.makeIterator()
        while let option = arguments.next() {
            if allowedValues.contains(option) {
                guard values[option] == nil, let value = arguments.next() else {
                    throw ToolError.usage("expected one value for \(option)")
                }
                values[option] = value
            } else if allowedFlags.contains(option) {
                guard flags.insert(option).inserted else {
                    throw ToolError.usage("duplicate option: \(option)")
                }
            } else {
                throw ToolError.usage("unknown option: \(option)")
            }
        }
        if allowedValues.contains("--pid") {
            switch (values["--pid"], values["--bundle"]) {
            case (let text?, nil):
                guard let pid = pid_t(text), pid > 0 else {
                    throw ToolError.usage("--pid must be a positive process ID")
                }
            case (nil, let bundle?) where !bundle.isEmpty: break
            default: throw ToolError.usage("specify exactly one of --pid or --bundle")
            }
        }
    }

    func nonnegativeInt(_ name: String, default defaultValue: Int) throws -> Int {
        guard let text = values[name] else { return defaultValue }
        guard let value = Int(text), value >= 0 else {
            throw ToolError.usage("\(name) must be a nonnegative integer")
        }
        return value
    }

    func target() throws -> AXUIElement {
        if let text = values["--pid"], let pid = pid_t(text), pid > 0 {
            return AXUIElementCreateApplication(pid)
        }
        guard let bundle = values["--bundle"] else {
            throw ToolError.usage("specify exactly one of --pid or --bundle")
        }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        guard let app = apps.first else {
            throw ToolError.failure("target app is not running", details: ["bundle": bundle])
        }
        guard apps.count == 1 else { throw ToolError.failure("multiple target apps; specify --pid") }
        return AXUIElementCreateApplication(app.processIdentifier)
    }
}

struct ElementInfo {
    let role: String
    let desc: String
    let title: String
    let value: String
    let position: CGPoint?
    let size: CGSize

    var window = ""

    var json: [String: any Sendable] {
        [
            "window": window, "role": role, "desc": desc, "title": title, "value": value,
            "x": integerCoordinate(position?.x ?? 0) ?? 0,
            "y": integerCoordinate(position?.y ?? 0) ?? 0,
            "w": integerCoordinate(size.width) ?? 0,
            "h": integerCoordinate(size.height) ?? 0
        ]
    }
}

struct ScannedElement<Reference> {
    let reference: Reference
    let info: ElementInfo
    var windowReference: Reference?
}

func matchingElements<Reference>(
    _ elements: [ScannedElement<Reference>], text: String, exact: Bool
) -> [ScannedElement<Reference>] {
    elements.filter { element in
        let info = element.info
        return [info.desc, info.title, info.value].contains { field in
            exact ? field == text : field.contains(text)
        }
    }
}

private let interactiveRoles: Set<String> = [
    "AXButton", "AXCheckBox", "AXMenuItem", "AXLink", "AXTextField", "AXTextArea",
    "AXPopUpButton", "AXRadioButton", "AXTab", "AXMenuButton", "AXComboBox",
    "AXSlider", "AXIncrementor", "AXDisclosureTriangle", "AXSwitch", "AXMenuBarItem"
]

private func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func axGeometry<Value>(_ raw: CFTypeRef?, _ type: AXValueType, _ value: inout Value) -> Bool {
    guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else {
        return false
    }
    let geometry = raw as! AXValue
    return withUnsafeMutablePointer(to: &value) { AXValueGetValue(geometry, type, $0) }
}

let defaultScanDepth = 24

func selectedMatch<T>(_ matches: [ScannedElement<T>], index: Int?, truncated: Bool) throws -> ScannedElement<T> {
    if truncated { throw ToolError.failure("incomplete scan; retry, narrow --window or increase --depth") }
    guard !matches.isEmpty else { throw ToolError.failure("no match", stdout: true) }
    if matches.count > 1 && index == nil {
        throw ToolError.failure("ambiguous match; specify --window or --index", details: [
            "matches": matches.count,
            "candidates": matches.prefix(20).map { $0.info.json }
        ], stdout: true)
    }
    let i = index ?? 0
    guard matches.indices.contains(i) else {
        throw ToolError.failure("index out of range", details: ["matches": matches.count], stdout: true)
    }
    return matches[i]
}

struct ScanResult<Reference> {
    let items: [ScannedElement<Reference>]
    var truncated: Bool

    func output(path: String?, metadata: Bool, warnings: FileHandle = .standardError) throws -> Any {
        let data = items.map { $0.info.json }
        if let path {
            let url = URL(fileURLWithPath: path)
            try writeScanFile(data, to: url)
            return ["output": url.path, "count": data.count, "truncated": truncated] as [String: Any]
        }
        if metadata { return ["elements": data, "truncated": truncated] as [String: Any] }
        if truncated { try outputJSON(["truncated": true], to: warnings) }
        return data
    }
}

// 扫描和点击共用遍历顺序、深度和节点预算。保留原窗口引用，同名窗口不能互相替代。
func scanElements<T>(
    windows: [T], depth: Int = defaultScanDepth, windowTitle: String?, limit: Int = 4000,
    title: (T) -> String, inspect: (T) -> (ElementInfo?, [T])
) -> ScanResult<T> {
    var truncated = false
    var items = [ScannedElement<T>]()
    var remaining = limit
    for window in windows {
        let name = title(window)
        guard windowTitle == nil || name == windowTitle else { continue }
        var pending = [(window, 0)]
        while let (element, level) = pending.popLast() {
            guard remaining > 0 else {
                return ScanResult(items: items, truncated: true)
            }
            remaining -= 1
            let (fields, children) = inspect(element)
            if var info = fields {
                info.window = name
                items.append(ScannedElement(reference: element, info: info, windowReference: window))
            }
            if children.isEmpty { continue }
            guard level < depth else { truncated = true; continue }
            if children.count > remaining { truncated = true }
            pending.append(contentsOf: children.prefix(remaining).reversed().map { ($0, level + 1) })
        }
    }
    return ScanResult(items: items, truncated: truncated)
}

private func collect(_ target: AXUIElement, depth: Int, all: Bool, windowTitle: String?) throws
    -> ScanResult<AXUIElement> {
    var windowValue: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &windowValue)
    guard error == .success else {
        throw ToolError.failure("cannot read AXWindows", details: ["ax_error": error.rawValue])
    }
    guard let windows = windowValue as? [AXUIElement] else {
        throw ToolError.failure("AXWindows did not return an array of elements")
    }

    // 区分“不提供此属性”和“树只读到一半”。后者不能用来证明某个匹配是唯一的。
    var incomplete = false
    func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value
        case .noValue, .attributeUnsupported: return nil
        default: incomplete = true; return nil
        }
    }
    var result = scanElements(windows: windows, depth: depth, windowTitle: windowTitle,
                              title: { read($0, kAXTitleAttribute) as? String ?? "" }) { element in
        let children = read(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        guard let role = read(element, kAXRoleAttribute) as? String else {
            incomplete = true
            return (nil, children)
        }
        guard interactiveRoles.contains(role) || (all && (role == "AXStaticText" || role == "AXImage")) else {
            return (nil, children)
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        let hasPosition = axGeometry(read(element, kAXPositionAttribute), .cgPoint, &position)
        _ = axGeometry(read(element, kAXSizeAttribute), .cgSize, &size)
        guard all || size.width > 0 || size.height > 0 else { return (nil, children) }
        let info = ElementInfo(role: role,
                               desc: read(element, kAXDescriptionAttribute) as? String ?? "",
                               title: read(element, kAXTitleAttribute) as? String ?? "",
                               value: read(element, kAXValueAttribute) as? String ?? "",
                               position: hasPosition ? position : nil, size: size)
        return (info, children)
    }
    result.truncated = result.truncated || incomplete
    return result
}

func jsonLine(_ value: Any) throws -> Data {
    var data = try JSONSerialization.data(withJSONObject: value)
    data.append(0x0A)
    return data
}

func writeScanFile(_ elements: [[String: Any]], to url: URL) throws {
    try jsonLine(elements).write(to: url, options: .atomic)
}

private func outputJSON(_ value: Any, to stream: FileHandle = .standardOutput) throws {
    try stream.write(contentsOf: jsonLine(value))
}

func integerCoordinate(_ value: CGFloat) -> Int? {
    Int(exactly: value.rounded(.towardZero))
}

private func coordinates(_ point: CGPoint) -> [Int]? {
    guard let x = integerCoordinate(point.x), let y = integerCoordinate(point.y) else { return nil }
    return [x, y]
}

func parsePoint(_ x: String, _ y: String) throws -> (point: CGPoint, coordinates: [Int]) {
    guard let x = Double(x), let y = Double(y) else {
        throw ToolError.usage("coordinates must be finite numbers")
    }
    let point = CGPoint(x: x, y: y)
    guard let location = coordinates(point) else {
        throw ToolError.usage("coordinates must be finite and in range")
    }
    return (point, location)
}

private func requireDisplay(at point: CGPoint) throws {
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(point, 0, nil, &count) == .success, count > 0 else {
        throw ToolError.failure("coordinates are outside the displays")
    }
}

private func requireEventAccess() throws {
    guard CGPreflightPostEventAccess() else {
        throw ToolError.failure("macOS did not grant permission to post input events")
    }
}

private func mouseEvent(_ type: CGEventType, at point: CGPoint) throws -> CGEvent {
    guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
        throw ToolError.failure("cannot create mouse event")
    }
    return event
}

private func keyEvents(_ key: CGKeyCode) throws -> (down: CGEvent, up: CGEvent) {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
        throw ToolError.failure("cannot create keyboard events")
    }
    return (down, up)
}

// 允许命中目标内部的普通标签或图像，遇到其他可交互元素则拒绝回退。
private func hitMatchesTarget(_ target: AXUIElement, at point: CGPoint, pid: pid_t) -> Bool {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
    var hit: AXUIElement?
    let result = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
    guard result == .success, var current = hit else { return false }
    var hitPID: pid_t = 0
    guard AXUIElementGetPid(current, &hitPID) == .success, hitPID == pid,
          let targetWindow = axAttribute(target, kAXWindowAttribute),
          let hitWindow = axAttribute(current, kAXWindowAttribute),
          CFEqual(hitWindow, targetWindow) else { return false }
    for _ in 0..<64 {
        if CFEqual(current, target) { return true }
        guard let role = axAttribute(current, kAXRoleAttribute) as? String,
              !interactiveRoles.contains(role),
              let parent = axAttribute(current, kAXParentAttribute),
              CFGetTypeID(parent) == AXUIElementGetTypeID() else {
            return false
        }
        current = parent as! AXUIElement
    }
    return false
}

struct ClickQuery {
    let options: Options
    let text: String
    let index: Int?
    let depth: Int

    init(_ args: [String]) throws {
        let options = try Options(args, values: ["--pid", "--bundle", "--window", "--match", "--index", "--depth"],
                                  flags: ["--exact", "--contains"])
        guard let text = options.values["--match"], !text.isEmpty,
              !options.flags.isSuperset(of: ["--exact", "--contains"]) else {
            throw ToolError.usage("click needs --match and at most one of --exact or --contains")
        }
        self.options = options
        self.text = text
        index = try options.values["--index"].map { _ in try options.nonnegativeInt("--index", default: 0) }
        depth = try options.nonnegativeInt("--depth", default: defaultScanDepth)
    }

    func select<T>(_ result: ScanResult<T>) throws -> (element: ScannedElement<T>, count: Int) {
        let matches = matchingElements(result.items, text: text, exact: !options.flags.contains("--contains"))
        return try (selectedMatch(matches, index: index, truncated: result.truncated), matches.count)
    }
}

private func verifyClick(_ selected: ScannedElement<AXUIElement>) throws {
    let element = selected.reference
    let info = selected.info
    guard let originalWindow = selected.windowReference,
          let window = axAttribute(element, kAXWindowAttribute), CFEqual(window, originalWindow),
          (axAttribute(originalWindow, kAXTitleAttribute) as? String ?? "") == info.window,
          axAttribute(element, kAXRoleAttribute) as? String == info.role,
          (axAttribute(element, kAXEnabledAttribute) as? Bool) != false,
          (axAttribute(element, kAXDescriptionAttribute) as? String ?? "") == info.desc,
          (axAttribute(element, kAXTitleAttribute) as? String ?? "") == info.title,
          (axAttribute(element, kAXValueAttribute) as? String ?? "") == info.value else {
        throw ToolError.failure("target changed before click")
    }
}

private func click(_ query: ClickQuery) throws -> [String: Any] {
    let scan = try collect(query.options.target(), depth: query.depth, all: false,
                           windowTitle: query.options.values["--window"])
    let (selected, count) = try query.select(scan)
    let element = selected.reference
    let info = selected.info
    try verifyClick(selected)
    let pressed = AXUIElementPerformAction(element, kAXPressAction as CFString)
    if pressed == .success {
        return ["clicked_axpress": info.json, "total_matches": count]
    }

    if pressed != .actionUnsupported && pressed != .notImplemented {
        throw ToolError.failure("AXPress did not complete", details: ["ax_error": pressed.rawValue])
    }
    guard let origin = info.position, info.size.width > 0, info.size.height > 0 else {
        throw ToolError.failure("AXPress failed and element has no usable bounds", details: ["ax_error": pressed.rawValue])
    }
    let center = CGPoint(x: origin.x + info.size.width / 2, y: origin.y + info.size.height / 2)
    guard let location = coordinates(center) else {
        throw ToolError.failure("AXPress failed and element has invalid coordinates", details: ["ax_error": pressed.rawValue])
    }
    try requireEventAccess()
    let down = try mouseEvent(.leftMouseDown, at: center)
    let up = try mouseEvent(.leftMouseUp, at: center)
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, pid > 0,
          hitMatchesTarget(element, at: center, pid: pid) else {
        throw ToolError.failure("AXPress failed and coordinates do not identify the selected element in the frontmost app",
                                details: ["ax_error": pressed.rawValue])
    }
    try verifyClick(selected)
    down.postToPid(pid)
    usleep(60000)
    up.postToPid(pid)
    return ["clicked_xy": info.json, "at": location, "total_matches": count]
}

private let keyCodes: [String: CGKeyCode] = [
    "return": 36, "tab": 48, "esc": 53, "escape": 53, "delete": 51, "space": 49,
    "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119,
    "pageup": 116, "pagedown": 121, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96
]
private let keyModifiers: [String: CGEventFlags] = [
    "--cmd": .maskCommand, "--shift": .maskShift, "--alt": .maskAlternate, "--ctrl": .maskControl
]

// 全局输入必须声明目标。每次发送前核对焦点，避免任务中途输入到另一个窗口。
private struct FocusGuard {
    let pid: pid_t
    let app: AXUIElement
    let window: CFTypeRef
    let field: CFTypeRef?
    let expectedTitle: String?

    init(_ options: Options, keyboard: Bool) throws {
        app = try options.target()
        var process: pid_t = 0
        guard AXUIElementGetPid(app, &process) == .success, process > 0,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == process,
              let current = axAttribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(current) == AXUIElementGetTypeID() else {
            throw ToolError.failure("target must be the frontmost app with a focused window")
        }
        pid = process
        window = current
        expectedTitle = options.values["--window"]
        if let title = expectedTitle,
           axAttribute(current as! AXUIElement, kAXTitleAttribute) as? String != title {
            throw ToolError.failure("unexpected focused window")
        }
        field = keyboard ? axAttribute(app, kAXFocusedUIElementAttribute) : nil
        if keyboard && field == nil { throw ToolError.failure("no focused element") }
    }

    func verify(point: CGPoint? = nil) throws {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let live = axAttribute(app, kAXFocusedWindowAttribute), CFEqual(window, live) else {
            throw ToolError.failure("focus changed")
        }
        if let expectedTitle, axAttribute(live as! AXUIElement, kAXTitleAttribute) as? String != expectedTitle {
            throw ToolError.failure("focused window title changed")
        }
        if let field {
            guard let live = axAttribute(app, kAXFocusedUIElementAttribute), CFEqual(field, live) else {
                throw ToolError.failure("focused element changed")
            }
        }
        if let point {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
                  let hit, let owner = axAttribute(hit, kAXWindowAttribute), CFEqual(window, owner) else {
                throw ToolError.failure("point does not belong to the focused window")
            }
        }
    }
}

private let focusOptions: Set<String> = ["--pid", "--bundle", "--window"]

private func sendKey(_ name: String, code: CGKeyCode, options: Options) throws -> [String: Any] {
    let focus = try FocusGuard(options, keyboard: true)
    try requireEventAccess()
    let events = try keyEvents(code)
    var flags = CGEventFlags()
    for (option, flag) in keyModifiers where options.flags.contains(option) { flags.insert(flag) }
    events.down.flags = flags
    events.up.flags = flags
    try focus.verify()
    events.down.postToPid(focus.pid)
    usleep(30000)
    events.up.postToPid(focus.pid)
    return ["key": name]
}

private func typeText(_ text: String, options: Options) throws -> [String: Any] {
    let focus = try FocusGuard(options, keyboard: true)
    if !text.isEmpty { try requireEventAccess() }
    for scalar in text.unicodeScalars {
        let events = try keyEvents(0)
        let units = Array(String(scalar).utf16)
        units.withUnsafeBufferPointer { buffer in
            events.down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
            events.up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
        }
        try focus.verify()
        events.down.postToPid(focus.pid)
        events.up.postToPid(focus.pid)
        usleep(8000)
    }
    return ["typed_len": text.count]
}

private func drag(from start: CGPoint, to end: CGPoint, options: Options) throws -> [String: Any] {
    let focus = try FocusGuard(options, keyboard: false)
    try focus.verify(point: start)
    try focus.verify(point: end)
    try requireDisplay(at: start)
    try requireDisplay(at: end)
    try requireEventAccess()
    let move = try mouseEvent(.mouseMoved, at: start)
    let down = try mouseEvent(.leftMouseDown, at: start)
    let up = try mouseEvent(.leftMouseUp, at: start)
    let dragSteps = try (1...15).map { step in
        let fraction = CGFloat(step) / 15
        let point = CGPoint(x: start.x + (end.x - start.x) * fraction,
                            y: start.y + (end.y - start.y) * fraction)
        return try mouseEvent(.leftMouseDragged, at: point)
    }
    try focus.verify(point: start)
    move.postToPid(focus.pid)
    usleep(80000)
    try focus.verify(point: start)
    down.postToPid(focus.pid)
    defer { up.postToPid(focus.pid) }
    usleep(80000)
    for event in dragSteps {
        // 中途换窗时在最后核对过的位置松开，绝不投递到尚未核对的终点。
        try focus.verify(point: event.location)
        up.location = event.location
        event.postToPid(focus.pid)
        usleep(16000)
    }
    return ["dragged": [coordinates(start), coordinates(end)].compactMap { $0 }]
}

private func pointer(_ command: String, point: CGPoint, location: [Int], options: Options) throws -> [String: Any] {
    let focus = try FocusGuard(options, keyboard: false)
    try requireDisplay(at: point)
    try requireEventAccess()
    if command == "hover" {
        let move = try mouseEvent(.mouseMoved, at: point)
        try focus.verify(point: point)
        move.postToPid(focus.pid)
        return ["hovered": location]
    }
    let down = try mouseEvent(.leftMouseDown, at: point)
    let up = try mouseEvent(.leftMouseUp, at: point)
    try focus.verify(point: point)
    down.postToPid(focus.pid)
    usleep(60000)
    up.postToPid(focus.pid)
    return ["clicked_xy": location]
}

// 先校验整个序列的参数，再拿桌面锁开始执行。每一步仍须重新确认实际焦点。
func prepareCommand(_ command: String, _ args: [String]) throws -> () throws -> Any {
    switch command {
    case "scan":
        let options = try Options(args, values: ["--pid", "--bundle", "--window", "--depth", "--output"],
                                  flags: ["--all", "--metadata"])
        let depth = try options.nonnegativeInt("--depth", default: defaultScanDepth)
        let path = options.values["--output"]
        guard path != "" else { throw ToolError.usage("--output requires a nonempty path") }
        return {
            let scan = try collect(options.target(), depth: depth, all: options.flags.contains("--all"),
                                   windowTitle: options.values["--window"])
            return try scan.output(path: path, metadata: options.flags.contains("--metadata"))
        }
    case "click":
        let query = try ClickQuery(args)
        return { try click(query) }
    case "clickxy", "hover":
        guard args.count >= 2 else { throw ToolError.usage("usage: axtool \(command) x y --bundle <id>") }
        let (point, location) = try parsePoint(args[0], args[1])
        let options = try Options(Array(args.dropFirst(2)), values: focusOptions)
        return { try pointer(command, point: point, location: location, options: options) }
    case "sequence":
        guard args.count == 1, let steps = try? JSONDecoder().decode([[String]].self, from: Data(args[0].utf8)),
              (1...50).contains(steps.count), steps.allSatisfy({ !$0.isEmpty && $0[0] != "sequence" }) else {
            throw ToolError.usage("sequence requires a JSON array of 1 to 50 argument arrays")
        }
        let actions = try steps.map { try prepareCommand($0[0], Array($0.dropFirst())) }
        return { try actions.map { try $0() } }
    case "type":
        guard let text = args.first else { throw ToolError.usage("type needs text and a target") }
        let options = try Options(Array(args.dropFirst()), values: focusOptions)
        return { try typeText(text, options: options) }
    case "key":
        guard let name = args.first?.lowercased(), let code = keyCodes[name] else {
            throw ToolError.usage("expected a key name: \(keyCodes.keys.sorted().joined(separator: ", "))")
        }
        let options = try Options(Array(args.dropFirst()), values: focusOptions, flags: Set(keyModifiers.keys))
        return { try sendKey(name, code: code, options: options) }
    case "drag":
        guard args.count >= 4 else { throw ToolError.usage("usage: axtool drag x1 y1 x2 y2 --bundle <id>") }
        let (start, _) = try parsePoint(args[0], args[1])
        let (end, _) = try parsePoint(args[2], args[3])
        let options = try Options(Array(args.dropFirst(4)), values: focusOptions)
        return { try drag(from: start, to: end, options: options) }
    default:
        throw ToolError.usage("usage: axtool scan|click|clickxy|hover|type|key|drag|sequence ...")
    }
}

#if !AXTOOL_TESTING
@main
struct AXTool {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            let command = args.first ?? ""
            let invoke = try prepareCommand(command, Array(args.dropFirst()))
            let result = try command == "scan" ? invoke() : ProcessLease.withLease(.desktop, invoke)
            try outputJSON(result)
        } catch ToolError.usage(let message) {
            try? outputJSON(["error": message], to: .standardError)
            exit(2)
        } catch ToolError.failure(let message, var details, let stdout) {
            details["error"] = message
            try? outputJSON(details, to: stdout ? .standardOutput : .standardError)
            exit(1)
        } catch {
            try? outputJSON(["error": error.localizedDescription], to: .standardError)
            exit(1)
        }
    }
}
#endif
