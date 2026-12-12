import ApplicationServices
import Foundation

@main
struct GeminiApproverCLI {
    static func main() {
        do {
            let session = try WatcherSession()
            guard AXIsProcessTrusted() else {
                fputs(L("未授权辅助功能，请先为启动命令的终端授权，再重新启动。") + "\n", stderr)
                exit(EX_NOPERM)
            }
            try ProcessLease.withLease(.approval) {
                try run(session)
            }
        } catch {
            fputs(L("无法启动监视器：%@", error.localizedDescription) + "\n", stderr)
            exit(EX_TEMPFAIL)
        }
    }

    private static func run(_ watcher: WatcherSession) throws {
        defer { withExtendedLifetime(watcher) {} }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        func log(_ message: String) {
            print("[\(formatter.string(from: Date()))] \(message)")
            fflush(stdout)
        }

        let control = ApprovalRunControl(running: true, autoSwitchBackground: watcher.background)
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

        try watcher.reportReady()
        log(watcher.background ? L("开始监视前后台对话") : L("开始监视当前对话"))
        var previousStatus = ""
        while let session = control.snapshot() {
            guard AXIsProcessTrusted() else {
                log(L("辅助功能授权已撤销，已停止审批。恢复授权后请手动启动。"))
                exit(EX_NOPERM)
            }
            var delay: TimeInterval = 1.5
            let status: String
            do {
                let result = try ProcessLease.withLease(.desktop) {
                    autoreleasepool { core.cycle(session) }
                }
                status = result.status
                if !result.connected { delay = 5 }
            } catch {
                status = error.localizedDescription
            }
            if status != previousStatus {
                previousStatus = status
                log(status)
            }
            Thread.sleep(forTimeInterval: delay)
        }
    }
}
