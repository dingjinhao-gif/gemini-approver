import CoreGraphics

@main
struct WindowPlacementTests {
    static func main() {
        let size = CGSize(width: 460, height: 672)
        let primary = CGRect(x: 0, y: 48, width: 1847, height: 1002)
        let secondary = CGRect(x: -1440, y: -80, width: 1440, height: 900)
        let screens = [primary, secondary]

        let firstOpen = MainWindowPlacement.origin(
            for: size, savedOrigin: nil, preferredScreen: secondary, screens: screens
        )
        precondition(firstOpen == CGPoint(x: -950, y: 34))

        let saved = CGPoint(x: -1260, y: 115)
        let restored = MainWindowPlacement.origin(
            for: size, savedOrigin: saved, preferredScreen: primary, screens: screens
        )
        precondition(restored == saved)

        let afterDisconnect = MainWindowPlacement.origin(
            for: size, savedOrigin: saved, preferredScreen: primary, screens: [primary]
        )
        precondition(afterDisconnect == CGPoint(x: 694, y: 213))

        let afterWorkAreaChange = MainWindowPlacement.origin(
            for: size, savedOrigin: CGPoint(x: 1550, y: 550), preferredScreen: secondary, screens: screens
        )
        precondition(afterWorkAreaChange == CGPoint(x: 1387, y: 378))

        let smallScreen = CGRect(x: 120, y: 10, width: 380, height: 560)
        let oversized = MainWindowPlacement.origin(
            for: size, savedOrigin: nil, preferredScreen: smallScreen, screens: [smallScreen]
        )
        precondition(oversized.x == smallScreen.minX && oversized.y + size.height == smallScreen.maxY)
        print("主窗口首次定位、恢复和显示器变更测试通过")
    }
}
