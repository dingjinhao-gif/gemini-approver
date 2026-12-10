import CoreGraphics

enum MainWindowPlacement {
    static func origin(
        for size: CGSize, savedOrigin: CGPoint?, preferredScreen: CGRect, screens: [CGRect]
    ) -> CGPoint {
        if let savedOrigin, savedOrigin.x.isFinite, savedOrigin.y.isFinite {
            let frame = CGRect(origin: savedOrigin, size: size)
            var nearestScreen = preferredScreen
            var largestOverlap: CGFloat = 0
            for screen in screens {
                let overlap = frame.intersection(screen)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                if area > largestOverlap {
                    largestOverlap = area
                    nearestScreen = screen
                }
            }
            if largestOverlap > 0 {
                return clamped(savedOrigin, size: size, to: nearestScreen)
            }
        }

        let center = CGPoint(x: (preferredScreen.midX - size.width / 2).rounded(),
                             y: (preferredScreen.midY - size.height / 2).rounded())
        return clamped(center, size: size, to: preferredScreen)
    }

    private static func clamped(_ origin: CGPoint, size: CGSize, to screen: CGRect) -> CGPoint {
        // Prioritize keeping the title bar and window controls visible when the window is larger than the screen.
        CGPoint(x: max(screen.minX, min(origin.x, screen.maxX - size.width)),
                y: min(screen.maxY - size.height, max(origin.y, screen.minY)))
    }
}
