import ApplicationServices
import Foundation

@main
struct GeminiApproverCLI {
    static func main() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        func log(_ message: String) {
            print("[\(formatter.string(from: Date()))] \(message)")
            fflush(stdout)
        }

        let control = ApprovalRunControl(running: true)
        let core = ApproverCore(
            accessibility: GeminiAccessibility(), control: control, isTrusted: AXIsProcessTrusted
        )
        core.onLog = { _, message, detail in
            if let detail, !detail.isEmpty {
                log(detail)
            } else if !message.isEmpty {
                log(message)
            }
        }

        log("watcher v3 started")
        var previousStatus = ""
        while let session = control.snapshot() {
            guard AXIsProcessTrusted() else {
                if previousStatus != "未授权辅助功能" {
                    previousStatus = "未授权辅助功能"
                    log(previousStatus)
                }
                Thread.sleep(forTimeInterval: 5)
                continue
            }
            let result = autoreleasepool { core.cycle(session) }
            if result.status != previousStatus {
                previousStatus = result.status
                log(result.status)
            }
            Thread.sleep(forTimeInterval: result.availability == .geminiNotRunning ? 5 : 1.5)
        }
    }
}
