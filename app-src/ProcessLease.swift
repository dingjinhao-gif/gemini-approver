import Darwin
import Foundation

/// 各入口使用同一目录。锁跟随打开的描述符，进程异常退出也会由系统释放。
final class ProcessLease: Sendable {
    enum Resource: String {
        case approval
        case desktop
    }

    enum LeaseError: LocalizedError {
        case busy(Resource)
        case unavailable(Int32)

        var errorDescription: String? {
            switch self {
            case .busy(.approval):
                return L("另一实例正在自动审批，请先暂停图形版或停止命令行版。")
            case .busy(.desktop):
                return L("桌面正在执行其他自动化操作，请稍后重试。")
            case .unavailable(let code):
                return L("无法锁定自动化操作：%@", String(cString: strerror(code)))
            }
        }
    }

    private let descriptor: Int32

    private init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        close(descriptor)
    }

    static func acquire(_ resource: Resource, directory: URL? = nil) throws -> ProcessLease {
        let fm = FileManager.default
        let root = directory ?? fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GeminiApprover/Locks", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = root.appendingPathComponent(resource.rawValue + ".lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw LeaseError.unavailable(errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK { throw LeaseError.busy(resource) }
            throw LeaseError.unavailable(code)
        }
        // 不删除锁文件。删除后新进程可能锁住另一个文件，两个进程会同时认为自己持锁。
        return ProcessLease(fd)
    }

    static func withLease<T>(_ resource: Resource, directory: URL? = nil, _ work: () throws -> T) throws -> T {
        let lease = try acquire(resource, directory: directory)
        return try withExtendedLifetime(lease, work)
    }
}
