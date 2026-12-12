import AppKit

final class MenuBarPanel: NSPanel {
    private static let cornerRadius: CGFloat = 16
    private let hosting: NSViewController
    private var anchor: (rect: CGRect, screen: NSScreen)?
    private weak var statusButton: NSStatusBarButton?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    init(hosting: NSViewController) {
        self.hosting = hosting
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .none

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        let content = NSViewController()
        content.view = background
        content.addChild(hosting)
        hosting.view.wantsLayer = true
        hosting.view.layer?.cornerRadius = Self.cornerRadius
        hosting.view.layer?.masksToBounds = true
        // 可见高度不足时，收缩滚动区而非压缩或截断退出按钮。
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = hosting.view
        hosting.view.setFrameSize(hosting.view.fittingSize)
        background.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: background.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor)
        ])
        contentViewController = content
        // The behind-window material and its shadow are composited separately from the view layer.
        background.maskImage = Self.roundedBackgroundMask()
    }

    static func roundedBackgroundMask() -> NSImage {
        let radius = cornerRadius
        let side = radius * 2 + 1
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { bounds in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show(from button: NSStatusBarButton, mouseLocation: CGPoint?) {
        let buttonRect = Self.screenRect(of: button)
        if let mouseLocation, let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            if let buttonRect, buttonRect.insetBy(dx: -1, dy: -1).contains(mouseLocation) {
                anchor = (buttonRect, screen)
            } else {
                // The status button's window can belong to a different display from the click.
                let height = NSStatusBar.system.thickness
                let width = max(button.bounds.width, height)
                anchor = (CGRect(x: mouseLocation.x - width / 2, y: screen.frame.maxY - height,
                                 width: width, height: height), screen)
            }
        } else if let buttonRect, let screen = NSScreen.screens.first(where: {
            $0.frame.contains(CGPoint(x: buttonRect.midX, y: buttonRect.midY))
        }) {
            anchor = (buttonRect, screen)
        } else {
            return
        }

        statusButton = button
        reposition()
        makeKeyAndOrderFront(nil)
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents.union(.keyDown)) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.window === self && event.keyCode == 53 {
                    self.dismiss()
                    return nil
                }
            } else if event.window !== self {
                self.dismissForOutsideClick()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] _ in
            self?.dismissForOutsideClick()
        }
    }

    func reposition() {
        guard let anchor else { return }
        hosting.view.layoutSubtreeIfNeeded()
        let size = hosting.view.fittingSize
        hosting.view.setFrameSize(size)
        let frame = Self.frame(for: size, below: anchor.rect, in: anchor.screen.visibleFrame)
        let sizeChanged = self.frame.size != frame.size
        setFrame(frame, display: isVisible)
        if sizeChanged { invalidateShadow() }
    }

    static func frame(for size: CGSize, below anchor: CGRect, in visible: CGRect) -> CGRect {
        let gap: CGFloat = 4
        let top = max(visible.minY, min(anchor.minY, visible.maxY) - gap)
        let width = min(size.width, visible.width)
        let height = min(size.height, top - visible.minY)
        let x = min(max(anchor.midX - width / 2, visible.minX), visible.maxX - width)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    func dismiss() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        anchor = nil
        statusButton = nil
        orderOut(nil)
    }

    private func dismissForOutsideClick() {
        let mouse = NSEvent.mouseLocation
        if let rect = statusButton.flatMap(Self.screenRect), rect.contains(mouse) { return }
        if anchor?.rect.contains(mouse) == true { return }
        dismiss()
    }

    private static func screenRect(of button: NSStatusBarButton) -> CGRect? {
        button.window?.convertToScreen(button.convert(button.bounds, to: nil))
    }
}
