import Foundation
import Darwin
import PulseDeckCore

/// Local sampler metadata only. There is deliberately no free-form message/payload API.
/// Own one instance per directory; calls on an instance are serialized.
public final class DiagnosticLog {
    public enum Source: String, Codable { case cpu, memory, gpu }

    private struct Entry: Encodable {
        let source: Source
        let availability: MetricAvailability
        let osError: Int32?
        let monotonicTime: TimeInterval
    }

    private let directory: URL
    private let current: URL
    private let previous: URL
    private let maxBytes: Int
    private let clock: () -> TimeInterval
    private let lock = NSLock()

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/\(ProductIdentity.appName)", isDirectory: true)
    }

    public init(directory: URL = DiagnosticLog.defaultDirectory, maxBytes: Int = 1_048_576,
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        guard maxBytes > 0 else { throw POSIXError(.EINVAL) }
        self.directory = directory
        current = directory.appendingPathComponent("collector.log")
        previous = directory.appendingPathComponent("collector.previous.log")
        self.maxBytes = min(maxBytes, 1_048_576)
        self.clock = clock
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        var attributes = stat()
        guard lstat(directory.path, &attributes) == 0 else { throw Self.posixError() }
        guard attributes.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.ENOTDIR) }
        guard chmod(directory.path, 0o700) == 0 else { throw Self.posixError() }
        // Bound and privatize files left by an earlier run too, without following symlinks.
        for file in [current, previous] {
            let descriptor = try openFile(file)
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw Self.posixError() }
            if info.st_size > self.maxBytes {
                guard ftruncate(descriptor, 0) == 0 else { throw Self.posixError() }
            }
        }
    }

    public func record(source: Source, availability: MetricAvailability, osError: Int32? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        let entry = Entry(source: source, availability: availability, osError: osError, monotonicTime: clock())
        var data = try JSONEncoder().encode(entry)
        data.append(0x0A)
        guard data.count <= maxBytes else { throw POSIXError(.EFBIG) }
        var descriptor = try openFile(current)
        defer { if descriptor >= 0 { close(descriptor) } }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Self.posixError() }
        if info.st_size > maxBytes - data.count {
            close(descriptor)
            descriptor = -1
            // rename replaces the old backup atomically; neither file can exceed the cap.
            guard rename(current.path, previous.path) == 0 else { throw Self.posixError() }
            descriptor = try openFile(current)
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw Self.posixError() }
                offset += written
            }
        }
    }

    private func openFile(_ file: URL) throws -> Int32 {
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw Self.posixError() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, fchmod(descriptor, 0o600) == 0 else {
            close(descriptor)
            throw POSIXError(.EACCES)
        }
        return descriptor
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
