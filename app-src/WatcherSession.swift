import Darwin
import Foundation

/// 监督进程只管理生命周期。实际执行审批的子进程持有用户锁并独立确认就绪。
final class WatcherSession {
    let background: Bool
    private let parent: pid_t?
    private var observer: DispatchSourceProcess?

    enum StartupError: LocalizedError {
        case usage
        case disconnected

        var errorDescription: String? {
            switch self {
            case .usage: return L("用法：./gemini_v3 [--background]")
            case .disconnected: return L("监督进程已经退出，停止审批。")
            }
        }
    }

    init(arguments: [String] = Array(CommandLine.arguments.dropFirst())) throws {
        var args = arguments
        if args.first == "--supervised" {
            guard args.count >= 2, let pid = pid_t(args[1]), pid > 1, getppid() == pid else {
                throw StartupError.disconnected
            }
            parent = pid
            args.removeFirst(2)
        } else {
            parent = nil
        }
        guard args.isEmpty || args == ["--background"] else { throw StartupError.usage }
        background = !args.isEmpty
        if let parent {
            let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
            // 即使主线程正在等辅助功能响应，监督进程失联也应立即停止。
            source.setRegistrationHandler {
                if getppid() != parent { _exit(EX_TEMPFAIL) }
            }
            source.setEventHandler { _exit(EX_TEMPFAIL) }
            source.resume()
            observer = source
            guard getppid() == parent else { throw StartupError.disconnected }
        }
    }

    deinit {
        observer?.cancel()
    }

    func reportReady() throws {
        guard let parent else { return }
        guard getppid() == parent else { throw StartupError.disconnected }
        let ready = URL(fileURLWithPath: ".gemini_v3-state/worker.ready")
        try Data("\(getpid())\n".utf8).write(to: ready, options: .atomic)
    }
}
