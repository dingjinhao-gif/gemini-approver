import AppKit

guard CommandLine.arguments.count == 2 else {
    fputs("用法: swift set-guide-icon.swift <使用说明文件>\n", stderr)
    exit(2)
}

// Finder uses the same icon size for every item. Transparent padding keeps this shortcut smaller.
let icon = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { _ in
    let tile = NSBezierPath(roundedRect: NSRect(x: 38, y: 7, width: 52, height: 52),
                           xRadius: 13, yRadius: 13)
    NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.78).setFill()
    tile.fill()
    NSColor(srgbRed: 0.30, green: 0.40, blue: 0.64, alpha: 0.28).setStroke()
    tile.lineWidth = 1.4
    tile.stroke()

    let page = NSBezierPath()
    page.move(to: NSPoint(x: 54, y: 20))
    page.line(to: NSPoint(x: 54, y: 46))
    page.line(to: NSPoint(x: 66, y: 46))
    page.line(to: NSPoint(x: 74, y: 38))
    page.line(to: NSPoint(x: 74, y: 20))
    page.close()
    page.move(to: NSPoint(x: 66, y: 46))
    page.line(to: NSPoint(x: 66, y: 38))
    page.line(to: NSPoint(x: 74, y: 38))
    page.move(to: NSPoint(x: 59, y: 32))
    page.line(to: NSPoint(x: 69, y: 32))
    page.move(to: NSPoint(x: 59, y: 27))
    page.line(to: NSPoint(x: 67, y: 27))
    page.lineWidth = 2.2
    page.lineCapStyle = .round
    page.lineJoinStyle = .round
    NSColor(srgbRed: 0.24, green: 0.33, blue: 0.53, alpha: 1).setStroke()
    page.stroke()
    return true
}

guard NSWorkspace.shared.setIcon(icon, forFile: CommandLine.arguments[1], options: []) else {
    fputs("无法设置DMG使用说明的自定义图标。\n", stderr)
    exit(1)
}
