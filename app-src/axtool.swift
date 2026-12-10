import Cocoa

// axtool — 通用 UI 自动化助手(经命令中继运行,继承批准助手的辅助功能权限)
// 用法:
//   axtool scan  (--pid N | --bundle id) [--depth N] [--all]     扫描交互元素,输出 JSON
//   axtool click (--pid N | --bundle id) --match "文字" [--index N] 点击匹配元素
//   axtool clickxy x y                                             按屏幕坐标点击

struct El {
    var role: String, desc: String, title: String, value: String
    var x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat
}

func axStr(_ el: AXUIElement, _ attr: String) -> String {
    var ref: CFTypeRef?
    AXUIElementCopyAttributeValue(el, attr as CFString, &ref)
    return (ref as? String) ?? ""
}

func findTarget() -> AXUIElement? {
    var pidV: pid_t?
    var bundle: String?
    var args = CommandLine.arguments
    for i in 0..<args.count {
        if args[i] == "--pid", i+1 < args.count { pidV = pid_t(args[i+1]) }
        if args[i] == "--bundle", i+1 < args.count { bundle = args[i+1] }
    }
    if let p = pidV { return AXUIElementCreateApplication(p) }
    if let b = bundle {
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == b {
            return AXUIElementCreateApplication(app.processIdentifier)
        }
    }
    return nil
}

func argVal(_ name: String) -> String? {
    let args = CommandLine.arguments
    for i in 0..<args.count where args[i] == name && i+1 < args.count { return args[i+1] }
    return nil
}

let interactiveRoles: Set<String> = [
    "AXButton", "AXCheckBox", "AXMenuItem", "AXLink", "AXTextField", "AXTextArea",
    "AXPopUpButton", "AXRadioButton", "AXTab", "AXMenuButton", "AXComboBox",
    "AXSlider", "AXIncrementor", "AXDisclosureTriangle", "AXSwitch", "AXMenuBarItem"
]

var axEls: [AXUIElement] = []

func walk(_ el: AXUIElement, _ depth: Int, _ maxDepth: Int, _ includeAll: Bool, _ out: inout [El], _ budget: inout Int) {
    if depth > maxDepth || budget <= 0 { return }
    budget -= 1
    let role = axStr(el, "AXRole")
    if interactiveRoles.contains(role) || (includeAll && (role == "AXStaticText" || role == "AXImage")) {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        AXUIElementCopyAttributeValue(el, "AXPosition" as CFString, &posRef)
        AXUIElementCopyAttributeValue(el, "AXSize" as CFString, &sizeRef)
        var p = CGPoint.zero, s = CGSize.zero
        if let pr = posRef { AXValueGetValue(pr as! AXValue, .cgPoint, &p) }
        if let sr = sizeRef { AXValueGetValue(sr as! AXValue, .cgSize, &s) }
        // 零尺寸元素跳过(未渲染),除非全量模式
        if includeAll || s.width > 0 || s.height > 0 {
            axEls.append(el)
            out.append(El(role: role,
                          desc: axStr(el, "AXDescription"),
                          title: axStr(el, "AXTitle"),
                          value: axStr(el, "AXValue"),
                          x: p.x, y: p.y, w: s.width, h: s.height))
        }
    }
    var kidsRef: CFTypeRef?
    AXUIElementCopyAttributeValue(el, "AXChildren" as CFString, &kidsRef)
    if let kids = kidsRef as? [AXUIElement] {
        for k in kids { walk(k, depth+1, maxDepth, includeAll, &out, &budget) }
    }
}

func collect(_ target: AXUIElement, _ maxDepth: Int, _ includeAll: Bool) -> [El] {
    axEls = []
    var out: [El] = []
    var budget = 4000
    var winRef: CFTypeRef?
    AXUIElementCopyAttributeValue(target, "AXWindows" as CFString, &winRef)
    if let wins = winRef as? [AXUIElement] {
        for w in wins { walk(w, 0, maxDepth, includeAll, &out, &budget) }
    }
    return out
}

func jsonEscape(_ s: String) -> String {
    var r = s.replacingOccurrences(of: "\\", with: "\\\\")
    r = r.replacingOccurrences(of: "\"", with: "\\\"")
    r = r.replacingOccurrences(of: "\n", with: "\\n")
    return r
}

func elJson(_ e: El) -> String {
    return "{\"role\":\"\(jsonEscape(e.role))\",\"desc\":\"\(jsonEscape(e.desc))\",\"title\":\"\(jsonEscape(e.title))\",\"value\":\"\(jsonEscape(e.value))\",\"x\":\(Int(e.x)),\"y\":\(Int(e.y)),\"w\":\(Int(e.w)),\"h\":\(Int(e.h))}"
}

guard CommandLine.arguments.count > 1 else {
    FileHandle.standardError.write("usage: axtool scan|click|clickxy ...\n".data(using: .utf8)!)
    exit(2)
}
let cmd = CommandLine.arguments[1]

if cmd == "clickxy" {
    guard CommandLine.arguments.count > 3, let x = Double(CommandLine.arguments[2]), let y = Double(CommandLine.arguments[3]) else {
        FileHandle.standardError.write("usage: axtool clickxy x y\n".data(using: .utf8)!)
        exit(2)
    }
    let pt = CGPoint(x: x, y: y)
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)
    let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
    down?.post(tap: .cghidEventTap)
    usleep(60000)
    up?.post(tap: .cghidEventTap)
    print("{\"clicked_xy\":[\(Int(x)),\(Int(y))]}")
    exit(0)
}

if cmd == "hover" {
    guard CommandLine.arguments.count > 3, let x = Double(CommandLine.arguments[2]), let y = Double(CommandLine.arguments[3]) else {
        FileHandle.standardError.write("usage: axtool hover x y\n".data(using: .utf8)!)
        exit(2)
    }
    let mv = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    mv?.post(tap: .cghidEventTap)
    print("{\"hovered\":[\(Int(x)),\(Int(y))]}")
    exit(0)
}

if cmd == "type" {
    // axtool type "文本" — 逐字符 unicode 键盘输入
    guard CommandLine.arguments.count > 2 else {
        FileHandle.standardError.write("usage: axtool type \"text\"\n".data(using: .utf8)!)
        exit(2)
    }
    let text = CommandLine.arguments[2]
    for scalar in text.unicodeScalars {
        var u = [UniChar](repeating: 0, count: 2)
        var len = 0
        let s = String(scalar)
        for (i, c) in s.utf16.enumerated() { u[i] = c; len += 1 }
        if let ev = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) {
            ev.keyboardSetUnicodeString(stringLength: len, unicodeString: &u)
            ev.post(tap: .cghidEventTap)
        }
        if let ev = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
            ev.keyboardSetUnicodeString(stringLength: len, unicodeString: &u)
            ev.post(tap: .cghidEventTap)
        }
        usleep(8000)
    }
    print("{\"typed_len\":\(text.count)}")
    exit(0)
}

if cmd == "key" {
    // axtool key return|tab|esc|delete|space|up|down|left|right [--cmd] [--shift] [--alt] [--ctrl]
    guard CommandLine.arguments.count > 2 else {
        FileHandle.standardError.write("usage: axtool key <name> [--cmd] [--shift] [--alt] [--ctrl]\n".data(using: .utf8)!)
        exit(2)
    }
    let keymap: [String: CGKeyCode] = [
        "return": 36, "tab": 48, "esc": 53, "escape": 53, "delete": 51, "space": 49,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119,
        "pageup": 116, "pagedown": 121, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96
    ]
    let name = CommandLine.arguments[2].lowercased()
    guard let code = keymap[name] else {
        FileHandle.standardError.write("unknown key, support: \(keymap.keys.sorted().joined(separator: ","))\n".data(using: .utf8)!)
        exit(2)
    }
    var flags = CGEventFlags()
    if CommandLine.arguments.contains("--cmd") { flags.insert(.maskCommand) }
    if CommandLine.arguments.contains("--shift") { flags.insert(.maskShift) }
    if CommandLine.arguments.contains("--alt") { flags.insert(.maskAlternate) }
    if CommandLine.arguments.contains("--ctrl") { flags.insert(.maskControl) }
    if let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) {
        down.flags = flags
        down.post(tap: .cghidEventTap)
    }
    usleep(30000)
    if let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) {
        up.flags = flags
        up.post(tap: .cghidEventTap)
    }
    print("{\"key\":\"\(name)\"}")
    exit(0)
}

if cmd == "drag" {
    guard CommandLine.arguments.count > 5,
          let x1 = Double(CommandLine.arguments[2]), let y1 = Double(CommandLine.arguments[3]),
          let x2 = Double(CommandLine.arguments[4]), let y2 = Double(CommandLine.arguments[5]) else {
        FileHandle.standardError.write("usage: axtool drag x1 y1 x2 y2\n".data(using: .utf8)!)
        exit(2)
    }
    let start = CGPoint(x: x1, y: y1), end = CGPoint(x: x2, y: y2)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(80000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(80000)
    let steps = 15
    for i in 1...steps {
        let xi = x1 + (x2 - x1) * Double(i) / Double(steps)
        let yi = y1 + (y2 - y1) * Double(i) / Double(steps)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: CGPoint(x: xi, y: yi), mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(16000)
    }
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)?.post(tap: .cghidEventTap)
    print("{\"dragged\":[[\(Int(x1)),\(Int(y1))],[\(Int(x2)),\(Int(y2))]]}")
    exit(0)
}

guard let target = findTarget() else {
    FileHandle.standardError.write("{\"error\":\"target not found (use --pid or --bundle)\"}\n".data(using: .utf8)!)
    exit(1)
}

if cmd == "scan" {
    let depth = Int(argVal("--depth") ?? "") ?? 12
    let all = CommandLine.arguments.contains("--all")
    let els = collect(target, depth, all)
    print("[")
    for (i, e) in els.enumerated() {
        print(elJson(e) + (i < els.count-1 ? "," : ""))
    }
    print("]")
} else if cmd == "click" {
    guard let match = argVal("--match") else {
        FileHandle.standardError.write("usage: axtool click --pid N --match str [--index N] [--exact]\n".data(using: .utf8)!)
        exit(2)
    }
    let wantIndex = Int(argVal("--index") ?? "0") ?? 0
    let exact = CommandLine.arguments.contains("--exact")
    let els = collect(target, 14, false)
    func hit(_ e: El) -> Bool {
        let fields = [e.desc, e.title, e.value]
        return fields.contains { exact ? $0 == match : $0.contains(match) && !$0.isEmpty }
    }
    let matches = els.filter(hit)
    if matches.isEmpty {
        print("{\"error\":\"no match\",\"match\":\"\(jsonEscape(match))\",\"scanned\":\(els.count)}")
        exit(1)
    }
    guard wantIndex < matches.count else {
        print("{\"error\":\"index out of range\",\"matches\":\(matches.count)}")
        exit(1)
    }
    let e = matches[wantIndex]
    // 优先 AXPress(不依赖窗口在前台);失败退化为坐标点击
    var pressed = false
    if let idx = els.firstIndex(where: { $0.desc == e.desc && $0.x == e.x && $0.y == e.y && $0.role == e.role }), idx < axEls.count {
        pressed = (AXUIElementPerformAction(axEls[idx], kAXPressAction as CFString) == .success)
    }
    if pressed {
        print("{\"clicked_axpress\":\(elJson(e)),\"total_matches\":\(matches.count)}")
        exit(0)
    }
    if e.w == 0 && e.h == 0 {
        print("{\"error\":\"element zero-size and AXPress failed\",\"el\":\(elJson(e))}")
        exit(1)
    }
    let cx = e.x + e.w/2, cy = e.y + e.h/2
    let pt = CGPoint(x: cx, y: cy)
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)
    let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
    down?.post(tap: .cghidEventTap)
    usleep(60000)
    up?.post(tap: .cghidEventTap)
    print("{\"clicked_xy\":\(elJson(e)),\"at\":[\(Int(cx)),\(Int(cy))],\"total_matches\":\(matches.count)}")
} else {
    FileHandle.standardError.write("unknown command\n".data(using: .utf8)!)
    exit(2)
}
