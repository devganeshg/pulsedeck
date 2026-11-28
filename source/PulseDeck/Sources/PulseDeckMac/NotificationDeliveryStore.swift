import Foundation
import Darwin
import PulseDeckCore

/// Separate private ledger; descriptor-relative atomic replacement never follows its leaf.
public final class NotificationDeliveryStore {
    private let directory: URL
    private let name = "notifications.private.json"
    public init(directory: URL = SessionStore.defaultDirectory) throws {
        self.directory = directory
        let fd = try openDirectory(); close(fd)
    }
    public func load() throws -> NotificationDeduper {
        let dir = try openDirectory(); defer { close(dir) }
        let fd: Int32
        do { fd = try file(name, dir: dir, flags: O_RDONLY) }
        catch let error as POSIXError where error.code == .ENOENT { return NotificationDeduper() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size <= 262144 else { throw SessionStore.Failure.tooLarge }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw Self.error() }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= 262144 else { throw SessionStore.Failure.tooLarge }
        }
        let ledger = try JSONDecoder().decode(NotificationDeduper.self, from: data)
        guard ledger.keys.count <= 512 else { throw SessionStore.Failure.tooLarge }
        return ledger
    }
    public func save(_ ledger: NotificationDeduper) throws {
        let dir = try openDirectory(); defer { close(dir) }
        do { let existing = try file(name, dir: dir, flags: O_RDONLY); close(existing) }
        catch let error as POSIXError where error.code == .ENOENT { }
        let temporary = ".notifications-\(UUID().uuidString).tmp"
        let fd = try file(temporary, dir: dir, flags: O_WRONLY | O_CREAT | O_EXCL)
        defer { close(fd); _ = unlinkat(dir, temporary, 0) }
        let data = try JSONEncoder().encode(ledger)
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw Self.error() }
                offset += written
            }
        }
        guard fsync(fd) == 0, renameat(dir, temporary, dir, name) == 0, fsync(dir) == 0 else { throw Self.error() }
    }
    private func file(_ name: String, dir: Int32, flags: Int32) throws -> Int32 {
        let fd = openat(dir, name, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Self.error() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, fchmod(fd, 0o600) == 0 else { close(fd); throw SessionStore.Failure.unsafePath }
        return fd
    }
    private func openDirectory() throws -> Int32 {
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.error() }
        do {
            let components = directory.standardizedFileURL.pathComponents.dropFirst()
            guard !components.isEmpty else { throw SessionStore.Failure.unsafePath }
            for (index, component) in components.enumerated() {
                if mkdirat(fd, component, 0o700) != 0 && errno != EEXIST { throw Self.error() }
                let leaf = index == components.count - 1
                let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (leaf ? O_NOFOLLOW : 0))
                guard next >= 0 else { throw Self.error() }
                close(fd); fd = next
                var info = stat()
                guard fstat(fd, &info) == 0 else { throw Self.error() }
                if leaf {
                    guard info.st_uid == geteuid(), fchmod(fd, 0o700) == 0 else { throw SessionStore.Failure.unsafePath }
                } else {
                    guard info.st_uid == 0 || info.st_uid == geteuid(),
                          info.st_mode & 0o022 == 0 || (info.st_uid == 0 && info.st_mode & S_ISVTX != 0) else { throw SessionStore.Failure.unsafePath }
                }
            }
            return fd
        } catch { close(fd); throw error }
    }
    private static func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
