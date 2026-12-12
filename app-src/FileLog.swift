import Foundation
import Darwin

/// 当前日志文件名固定。上次写入跨日时归档，按最后写入时间清理旧日志。
final class FileLog: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private let fm = FileManager.default
    private var days = 30
    private var nextCheck = Date.distantPast
    private var directory: URL { url.deletingLastPathComponent() }
    private var prefix: String { url.lastPathComponent + ".archive-" }

    init(url: URL) {
        self.url = url
    }

    func setRetentionDays(_ days: Int) {
        lock.lock()
        defer { lock.unlock() }
        self.days = max(days, 0)
        nextCheck = .distantPast
    }

    func prepare() throws { try withHandle { _ in } }

    func append(_ line: String) throws {
        try withHandle { handle in
            try handle.write(contentsOf: Data(line.utf8))
        }
    }

    func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        guard fm.fileExists(atPath: directory.path) else { return }
        try checkDirectory()
        try prune(before: .distantFuture, includeCurrent: true)
        nextCheck = .distantPast
    }

    private func checkDirectory() throws {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & 0o777 == 0o700) || fchmod(fd, 0o700) == 0 else {
            throw POSIXError(.EPERM)
        }
    }

    private func prune(before cutoff: Date, includeCurrent: Bool) throws {
        for file in try fm.contentsOfDirectory(atPath: directory.path) {
            let archived = file.hasPrefix(prefix) && UUID(uuidString: String(file.dropFirst(prefix.count))) != nil
            guard archived || (includeCurrent && file == url.lastPathComponent) else { continue }
            let path = directory.appendingPathComponent(file)
            let attrs = try fm.attributesOfItem(atPath: path.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let modified = attrs[.modificationDate] as? Date, modified < cutoff else { continue }
            try fm.removeItem(at: path)
        }
    }

    private func rotateIfNeeded() throws {
        let now = Date()
        guard now >= nextCheck else { return }
        let calendar = Calendar.current
        if fm.fileExists(atPath: url.path) {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else { throw POSIXError(.EINVAL) }
            if let modified = attrs[.modificationDate] as? Date, modified < calendar.startOfDay(for: now) {
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                try fm.moveItem(at: url, to: directory.appendingPathComponent(prefix + UUID().uuidString))
            }
        }
        if days > 0 { try prune(before: now.addingTimeInterval(-Double(days) * 86400), includeCurrent: false) }
        nextCheck = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
    }

    private func withHandle(_ use: (FileHandle) throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try checkDirectory()
        try rotateIfNeeded()
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG,
              (info.st_mode & 0o777 == 0o600) || fchmod(fd, 0o600) == 0 else { throw POSIXError(.EPERM) }
        try use(handle)
    }
}
