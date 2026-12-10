import Cocoa

enum ToolError: Error {
    case usage(String)
    case failure(String, details: [String: Any] = [:], stdout: Bool = false)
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
    }

    func nonnegativeInt(_ name: String, default defaultValue: Int) throws -> Int {
        guard let text = values[name] else { return defaultValue }
        guard let value = Int(text), value >= 0 else {
            throw ToolError.usage("\(name) must be a nonnegative integer")
        }
        return value
    }

    func target() throws -> AXUIElement {
        switch (values["--pid"], values["--bundle"]) {
        case (let text?, nil):
            guard let pid = pid_t(text), pid > 0 else {
                throw ToolError.usage("--pid must be a positive process ID")
            }
            return AXUIElementCreateApplication(pid)
        case (nil, let bundle?) where !bundle.isEmpty:
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
                throw ToolError.failure("target app is not running", details: ["bundle": bundle])
            }
            return AXUIElementCreateApplication(app.processIdentifier)
        default:
            throw ToolError.usage("specify exactly one of --pid or --bundle")
        }
    }
}

struct ElementInfo {
    let role: String
    let desc: String
    let title: String
    let value: String
    let position: CGPoint?
    let size: CGSize

    var json: [String: Any] {
        [
            "role": role, "desc": desc, "title": title, "value": value,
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

private func axGeometry<Value>(_ element: AXUIElement, _ name: String, _ type: AXValueType, _ value: inout Value) -> Bool {
    guard let raw = axAttribute(element, name), CFGetTypeID(raw) == AXValueGetTypeID() else {
        return false
    }
    let geometry = raw as! AXValue
    return withUnsafeMutablePointer(to: &value) { AXValueGetValue(geometry, type, $0) }
}

private func collect(_ target: AXUIElement, depth maxDepth: Int, all: Bool) throws -> [ScannedElement<AXUIElement>] {
    var windowValue: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &windowValue)
    guard error == .success else {
        throw ToolError.failure("cannot read AXWindows", details: ["ax_error": error.rawValue])
    }
    guard let windows = windowValue as? [AXUIElement] else {
        throw ToolError.failure("AXWindows did not return an array of elements")
    }

    var pending = windows.reversed().map { (element: $0, depth: 0) }
    var results: [ScannedElement<AXUIElement>] = []
    var remaining = 4000
    while remaining > 0, let entry = pending.popLast() {
        remaining -= 1
        let element = entry.element
        let role = axAttribute(element, kAXRoleAttribute) as? String ?? ""
        if interactiveRoles.contains(role) || (all && (role == "AXStaticText" || role == "AXImage")) {
            var position = CGPoint.zero
            var size = CGSize.zero
            let hasPosition = axGeometry(element, kAXPositionAttribute, .cgPoint, &position)
            _ = axGeometry(element, kAXSizeAttribute, .cgSize, &size)
            if all || size.width > 0 || size.height > 0 {
                let info = ElementInfo(
                    role: role,
                    desc: axAttribute(element, kAXDescriptionAttribute) as? String ?? "",
                    title: axAttribute(element, kAXTitleAttribute) as? String ?? "",
                    value: axAttribute(element, kAXValueAttribute) as? String ?? "",
                    position: hasPosition ? position : nil,
                    size: size
                )
                results.append(ScannedElement(reference: element, info: info))
            }
        }
        if entry.depth < maxDepth, let children = axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
            pending.append(contentsOf: children.reversed().map { ($0, entry.depth + 1) })
        }
    }
    return results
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

private func click(_ args: [String]) throws -> [String: Any] {
    let options = try Options(args, values: ["--pid", "--bundle", "--match", "--index"], flags: ["--exact"])
    guard let text = options.values["--match"], !text.isEmpty else {
        throw ToolError.usage("click requires nonempty --match")
    }
    let index = try options.nonnegativeInt("--index", default: 0)
    let target = try options.target()
    let elements = try collect(target, depth: 14, all: false)
    let matches = matchingElements(elements, text: text, exact: options.flags.contains("--exact"))
    guard !matches.isEmpty else {
        throw ToolError.failure("no match", details: ["match": text, "scanned": elements.count], stdout: true)
    }
    guard matches.indices.contains(index) else {
        throw ToolError.failure("index out of range", details: ["matches": matches.count], stdout: true)
    }
    let selected = matches[index]
    let element = selected.reference
    let info = selected.info
    let pressed = AXUIElementPerformAction(element, kAXPressAction as CFString)
    if pressed == .success {
        return ["clicked_axpress": info.json, "total_matches": matches.count]
    }

    if pressed == .cannotComplete {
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
    down.postToPid(pid)
    usleep(60000)
    up.postToPid(pid)
    return ["clicked_xy": info.json, "at": location, "total_matches": matches.count]
}

private let keyCodes: [String: CGKeyCode] = [
    "return": 36, "tab": 48, "esc": 53, "escape": 53, "delete": 51, "space": 49,
    "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119,
    "pageup": 116, "pagedown": 121, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96
]
private let keyModifiers: [String: CGEventFlags] = [
    "--cmd": .maskCommand, "--shift": .maskShift, "--alt": .maskAlternate, "--ctrl": .maskControl
]

private func sendKey(_ args: [String]) throws -> [String: Any] {
    guard let name = args.first?.lowercased(), let code = keyCodes[name] else {
        throw ToolError.usage("expected a key name: \(keyCodes.keys.sorted().joined(separator: ", "))")
    }
    let options = try Options(Array(args.dropFirst()), flags: Set(keyModifiers.keys))
    try requireEventAccess()
    let events = try keyEvents(code)
    var flags = CGEventFlags()
    for (option, flag) in keyModifiers where options.flags.contains(option) { flags.insert(flag) }
    events.down.flags = flags
    events.up.flags = flags
    events.down.post(tap: .cghidEventTap)
    usleep(30000)
    events.up.post(tap: .cghidEventTap)
    return ["key": name]
}

private func typeText(_ args: [String]) throws -> [String: Any] {
    guard args.count == 1 else { throw ToolError.usage("usage: axtool type \"text\"") }
    let text = args[0]
    if !text.isEmpty { try requireEventAccess() }
    for scalar in text.unicodeScalars {
        let events = try keyEvents(0)
        let units = Array(String(scalar).utf16)
        units.withUnsafeBufferPointer { buffer in
            events.down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
            events.up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
        }
        events.down.post(tap: .cghidEventTap)
        events.up.post(tap: .cghidEventTap)
        usleep(8000)
    }
    return ["typed_len": text.count]
}

private func drag(_ args: [String]) throws -> [String: Any] {
    guard args.count == 4 else { throw ToolError.usage("usage: axtool drag x1 y1 x2 y2") }
    let (start, startCoordinates) = try parsePoint(args[0], args[1])
    let (end, endCoordinates) = try parsePoint(args[2], args[3])
    try requireDisplay(at: start)
    try requireDisplay(at: end)
    try requireEventAccess()
    let move = try mouseEvent(.mouseMoved, at: start)
    let down = try mouseEvent(.leftMouseDown, at: start)
    let up = try mouseEvent(.leftMouseUp, at: end)
    let dragSteps = try (1...15).map { step in
        let fraction = CGFloat(step) / 15
        let point = CGPoint(x: start.x + (end.x - start.x) * fraction,
                            y: start.y + (end.y - start.y) * fraction)
        return try mouseEvent(.leftMouseDragged, at: point)
    }
    move.post(tap: .cghidEventTap)
    usleep(80000)
    down.post(tap: .cghidEventTap)
    usleep(80000)
    for event in dragSteps {
        event.post(tap: .cghidEventTap)
        usleep(16000)
    }
    up.post(tap: .cghidEventTap)
    return ["dragged": [startCoordinates, endCoordinates]]
}

private func run(_ command: String, _ args: [String]) throws -> Any {
    switch command {
    case "scan":
        let options = try Options(args, values: ["--pid", "--bundle", "--depth", "--output"], flags: ["--all"])
        let depth = try options.nonnegativeInt("--depth", default: 12)
        let path = options.values["--output"]
        guard path != "" else { throw ToolError.usage("--output requires a nonempty path") }
        let elements = try collect(options.target(), depth: depth, all: options.flags.contains("--all"))
        let data = elements.map { $0.info.json }
        if let path {
            let url = URL(fileURLWithPath: path)
            try writeScanFile(data, to: url)
            return ["output": url.path, "count": data.count]
        }
        return data
    case "click":
        return try click(args)
    case "clickxy", "hover":
        guard args.count == 2 else { throw ToolError.usage("usage: axtool \(command) x y") }
        let (point, location) = try parsePoint(args[0], args[1])
        try requireDisplay(at: point)
        try requireEventAccess()
        if command == "hover" {
            try mouseEvent(.mouseMoved, at: point).post(tap: .cghidEventTap)
            return ["hovered": location]
        }
        let down = try mouseEvent(.leftMouseDown, at: point)
        let up = try mouseEvent(.leftMouseUp, at: point)
        down.post(tap: .cghidEventTap)
        usleep(60000)
        up.post(tap: .cghidEventTap)
        return ["clicked_xy": location]
    case "type":
        return try typeText(args)
    case "key":
        return try sendKey(args)
    case "drag":
        return try drag(args)
    default:
        throw ToolError.usage("usage: axtool scan|click|clickxy|hover|type|key|drag ...")
    }
}

// 打包直接编译此文件，测试会编译同一份代码并关闭命令行入口。
#if !AXTOOL_TESTING
private func runCommandLineTool() {
    let args = Array(CommandLine.arguments.dropFirst())
    do {
        try outputJSON(run(args.first ?? "", Array(args.dropFirst())))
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

let _ = runCommandLineTool()
#endif
