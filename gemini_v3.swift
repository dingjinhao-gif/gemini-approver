import Cocoa
import ApplicationServices

// Gemini auto-approver v3: sidebar-status driven.
// - polls sidebar (cheap) for conversations marked 需要注意/等待/需要输入
// - switches to each, clicks 允许, then restores original conversation
// - also fast-clicks approvals in the active conversation

func axCopy<T>(_ el: AXUIElement, _ attr: String) -> T? {
    var v: AnyObject?
    if AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success { return v as? T }
    return nil
}

func ts() -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
    return f.string(from: Date())
}

func log(_ s: String) {
    print("[\(ts())] \(s)")
    fflush(stdout)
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

var curPid: pid_t = 0
var app: AXUIElement = AXUIElementCreateApplication(0)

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

// MARK: - Sidebar scanning

struct ConvItem {
    var el: AXUIElement
    var desc: String
    var name: String
    var status: String
}

func parseConv(_ desc: String) -> (String, String)? {
    // format: “对话名”，状态   or plain name without status
    guard let start = desc.firstIndex(of: "“"), let end = desc.lastIndex(of: "”"), end > start else {
        return nil
    }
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
    if role == "AXOutline" {
        if let d: String = axCopy(el, "AXDescription"), d.contains("边栏") || d.lowercased().contains("sidebar") { return el }
        return el // only one outline anyway
    }
    if role == "AXScrollArea" {
        // sidebar scroll area is small width (~230px); but main content scroll is wider.
        let (_, s) = posSize(el)
        if s.width > 300 {
            // still need to check children in case outline nested? sidebar never inside wide scroll. prune.
            return nil
        }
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

// MARK: - Approval clicking

var pruneFrame = CGRect.zero
var pruneOn = false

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
            log("CLICKED allow [\(Int(p.x)),\(Int(p.y)) \(Int(s.width))x\(Int(s.height))] desc=\(d)")
            return 1
        }
        return 0
    }
    guard let kids: [AXUIElement] = axCopy(el, kAXChildrenAttribute) else { return 0 }
    for c in kids { n += clickAllows(c, depth: depth + 1) }
    return n
}

// MARK: - Main loop

log("watcher v3 started")
var roundNum = 0

while true {
    if !reconnect() {
        log("Gemini not running, retry in 5s")
        Thread.sleep(forTimeInterval: 5)
        continue
    }
    roundNum += 1
    autoreleasepool {
        guard let win = mainWindow() else {
            log("no window")
            return
        }
        let winTitle: String = axCopy(win, kAXTitleAttribute) ?? ""
        let items = scanSidebar(win)
        if roundNum % 100 == 1 {
            log("sidebar: \(items.count) conversations, statuses: \(items.map { "\($0.name.prefix(10))[\($0.status.isEmpty ? "-" : $0.status)]" }.joined(separator: " "))")
        }
        let needy = items.filter { needsAttention($0) }
        if needy.isEmpty {
            // fast path: pruned scan for visible approval in active conversation
            let (wp, ws) = posSize(win)
            pruneFrame = CGRect(origin: wp, size: ws)
            pruneOn = true
            let n = clickAllows(win, depth: 0)
            pruneOn = false
            if n > 0 { log("clicked \(n) allow(s) in active conversation (no sidebar flag)") }
        } else {
            // remember originally active conversation name (from window title)
            let origName = winTitle.replacingOccurrences(of: "Gemini - ", with: "")
            var switched = false
            for item in needy {
                let isActive = winTitle.contains(item.name)
                if !isActive {
                    log("switching to '\(item.name)' (status=\(item.status))")
                    AXUIElementPerformAction(item.el, kAXPressAction as CFString)
                    Thread.sleep(forTimeInterval: 1.5)
                    switched = true
                }
                // scan & click, repeat a few times since approvals may chain
                for _ in 0..<3 {
                    guard let w2 = mainWindow() else { break }
                    let n = clickAllows(w2, depth: 0)
                    if n == 0 { break }
                    log("clicked \(n) allow(s) in '\(item.name)'")
                    Thread.sleep(forTimeInterval: 1.0)
                }
            }
            // restore original conversation if we switched away
            if switched {
                if let origItem = scanSidebar(win).first(where: { origName.contains($0.name) || $0.name == origName }) {
                    log("restoring '\(origItem.name)'")
                    AXUIElementPerformAction(origItem.el, kAXPressAction as CFString)
                }
            }
        }
    }
    Thread.sleep(forTimeInterval: 1.5)
}
