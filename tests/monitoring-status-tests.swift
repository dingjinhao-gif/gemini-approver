@main
enum MonitoringStatusTests {
    static func main() {
        let cases: [(ApprovalAvailability, MonitoringStatus)] = [
            (.geminiNotRunning, .waitingForGemini),
            (.waitingForWindow, .waitingForWindow),
            (.windowAvailable, .monitoring)
        ]

        for (availability, expected) in cases {
            for running in [false, true] {
                let blocked = MonitoringStatus(trusted: false, running: running, availability: availability)
                precondition(blocked == .waitingForAuthorization)
                precondition(blocked.actionTitle == "打开授权设置" && blocked.actionIsPrimary)
            }

            let paused = MonitoringStatus(trusted: true, running: false, availability: availability)
            precondition(paused == .paused)
            precondition(paused.actionTitle == "开始监视" && paused.actionIsPrimary)

            let active = MonitoringStatus(trusted: true, running: true, availability: availability)
            precondition(active == expected)
            precondition(active.actionTitle == "暂停监视" && !active.actionIsPrimary)
        }

        precondition(MonitoringStatus.waitingForWindow.title == "等待Gemini窗口")
        precondition(ProtocolCopyFeedback.copied.title == "已复制")
        precondition(ProtocolCopyFeedback.failed.title == "复制失败")
        print("监视状态与主操作测试通过")
    }
}
