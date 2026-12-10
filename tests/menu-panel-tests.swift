import AppKit

@main
struct MenuPanelTests {
    @MainActor
    static func main() {
        let primary = CGRect(x: 0, y: 0, width: 1847, height: 1050)
        let size = CGSize(width: 252, height: 386)
        let button = CGRect(x: 1280, y: 1050, width: 30, height: 30)
        let frame = MenuBarPanel.frame(for: size, below: button, in: primary)
        precondition(frame.midX == button.midX && frame.maxY == 1046 && frame.size == size)
        precondition(primary.contains(frame))

        let rightButton = CGRect(x: 1838, y: 1050, width: 30, height: 30)
        let rightFrame = MenuBarPanel.frame(for: size, below: rightButton, in: primary)
        precondition(rightFrame.maxX == primary.maxX && primary.contains(rightFrame))

        let secondary = CGRect(x: -1440, y: -900, width: 1440, height: 900)
        let secondaryButton = CGRect(x: -1435, y: -30, width: 30, height: 30)
        let secondaryFrame = MenuBarPanel.frame(for: size, below: secondaryButton, in: secondary)
        precondition(secondaryFrame.minX == -1440 && secondaryFrame.maxY == -34)
        precondition(secondary.contains(secondaryFrame))

        let tallerFrame = MenuBarPanel.frame(for: CGSize(width: 252, height: 425), below: button, in: primary)
        precondition(tallerFrame.maxY == frame.maxY && primary.contains(tallerFrame))

        let shiftedButton = CGRect(x: 1280, y: 1070, width: 30, height: 30)
        let clampedFrame = MenuBarPanel.frame(for: size, below: shiftedButton, in: primary)
        precondition(clampedFrame.maxY == primary.maxY - 4 && primary.contains(clampedFrame))

        let mask = MenuBarPanel.roundedBackgroundMask()
        checkMask(mask, size: mask.size, scale: 1)
        checkMask(mask, size: size, scale: 2)
        print("菜单栏浮窗定位与圆角蒙版测试通过")
    }

    @MainActor
    private static func checkMask(_ mask: NSImage, size: CGSize, scale: Int) {
        let width = Int(size.width) * scale
        let height = Int(size.height) * scale
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            preconditionFailure("无法建立圆角蒙版测试画布")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        mask.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()

        let outside = 3 * scale
        let inside = 7 * scale
        for x in [outside, width - 1 - outside] {
            for y in [outside, height - 1 - outside] {
                precondition(bitmap.colorAt(x: x, y: y)!.alphaComponent < 0.05)
            }
        }
        for x in [inside, width - 1 - inside] {
            for y in [inside, height - 1 - inside] {
                precondition(bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.95)
            }
        }
        precondition(bitmap.colorAt(x: width / 2, y: height / 2)!.alphaComponent > 0.95)
    }
}
