import Foundation
import Darwin

final class FileLog: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()

    init(url: URL) {
        self.url = url
    }

    func prepare() throws {
        try withHandle { _ in }
    }

    func append(_ line: String) throws {
        try withHandle { handle in
            try handle.write(contentsOf: Data(line.utf8))
        }
    }

    private func withHandle(_ use: (FileHandle) throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain, code: Int(errno),
                userInfo: [NSFilePathErrorKey: url.path]
            )
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try use(handle)
    }
}
