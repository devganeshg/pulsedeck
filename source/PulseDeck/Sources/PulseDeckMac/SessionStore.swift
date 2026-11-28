import Foundation
import Darwin
import PulseDeckCore

/// Private, cross-process transactions. Plain reads do not perform age-based cleanup.
public final class SessionStore {
    public enum Failure: Error { case unsafePath, lockTimeout, corruptState, unsupportedVersion, tooLarge }
    public static let maximumStateBytes = 10 * 1_048_576
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(ProductIdentity.supportDirectoryName)", isDirectory: true)
    }

    private struct Version: Decodable { let version: Int }
    private struct Envelope: Codable { let version: Int; let records: [SessionRecord] }
    private let directory: URL
    private let processLiveness: (Int32) -> SessionLiveness

    public init(directory: URL = SessionStore.defaultDirectory,
                processLiveness: @escaping (Int32) -> SessionLiveness = SessionStore.localProcessLiveness) throws {
        self.directory = directory
        self.processLiveness = processLiveness
        let fd = try openDirectory()
        close(fd)
    }

    public func read() throws -> [SessionRecord] {
        try transaction { dir in try load(dir) }
    }

    /// Only explicit local metadata can establish a PID. Payload PID/host/TTY are not trusted.
    public func update(_ event: ClaudeEvent, at: Date, metadata: ClaudeHostMetadata? = nil) throws {
        guard event.kind != .unknown,
              event.kind != .notification || (event.notificationType != nil && event.notificationType != .unknown) else { return }
        try transaction { dir in
            var records = try loadRecovering(dir).records
            let projected = ClaudeEvent(sessionID: event.sessionID, cwd: event.cwd, kind: event.kind,
                notificationType: event.notificationType, agentID: event.agentID,
                parentSessionID: event.parentSessionID, parentAgentID: event.parentAgentID,
                processID: metadata?.processID, host: metadata?.host, tty: metadata?.tty,
                backgroundTaskCount: event.backgroundTaskCount, sessionCronCount: event.sessionCronCount)
            var reducer = SessionReducer(records: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }))
            reducer.apply(projected, at: at)
            records = cleaned(Array(reducer.records.values), at: at)
            try persist(records, in: dir)
        }
    }

    /// App refresh/ingestion may clean up; reading alone never silently rewrites state.
    @discardableResult public func refresh(at: Date) throws -> [SessionRecord] {
        try transaction { dir in
            let loaded = try loadRecovering(dir)
            let records = ordered(cleaned(loaded.records, at: at))
            if loaded.recovered || records != loaded.records {
                try persist(records, in: dir)
            }
            return records
        }
    }

    /// Removes only waits the user was shown and that are still the same wait (id + stateChangedAt),
    /// so a session that resumed between the snapshot and the click is never dropped.
    @discardableResult public func clearWaiting(matching shown: [SessionRecord], at: Date) throws -> Int {
        guard !shown.isEmpty else { return 0 }
        let targets = Dictionary(shown.map { ($0.id, $0.stateChangedAt) }, uniquingKeysWith: { first, _ in first })
        return try transaction { dir in
            let loaded = try loadRecovering(dir)
            let kept = loaded.records.filter { !($0.isWaiting && targets[$0.id] == $0.stateChangedAt) }
            let removed = loaded.records.count - kept.count
            if removed > 0 || loaded.recovered { try persist(ordered(cleaned(kept, at: at)), in: dir) }
            return removed
        }
    }

    /// A caller must first validate that the PID belongs to its session. kill(0) cannot detect reuse.
    public static func localProcessLiveness(_ pid: Int32) -> SessionLiveness {
        guard pid > 0 else { return .unknown }
        if kill(pid, 0) == 0 { return .alive }
        switch errno {
        case EPERM: return .alive
        case ESRCH: return .confirmedDead
        default: return .unknown
        }
    }

    private func cleaned(_ records: [SessionRecord], at: Date) -> [SessionRecord] {
        records.compactMap { original in
            var record = original
            if record.liveness != .ended && record.liveness != .confirmedDead {
                let status = record.processID.flatMap { $0 > 0 ? processLiveness($0) : nil } ?? .unknown
                let next: SessionLiveness = [.alive, .confirmedDead].contains(status) ? status : .unknown
                if next != record.liveness {
                    record.liveness = next
                    record.livenessChangedAt = next == .unknown ? nil : at
                }
            }
            switch record.liveness {
            case .alive: return record
            case .ended, .confirmedDead:
                // Repair old missing confirmation once; never reset it on subsequent refreshes.
                if record.livenessChangedAt == nil { record.livenessChangedAt = at }
                return at.timeIntervalSince(record.livenessChangedAt!) >= 86400 ? nil : record
            case .unknown:
                return at.timeIntervalSince(record.lastActivityAt) >= 7 * 86400 ? nil : record
            }
        }
    }

    private func transaction<T>(_ body: (Int32) throws -> T) throws -> T {
        let dir = try openDirectory()
        defer { close(dir) }
        let lock = try ownedFile(".sessions.lock", in: dir, flags: O_RDWR | O_CREAT)
        defer { close(lock) }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.500
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR else { throw Self.posixError() }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw Failure.lockTimeout }
            // Avoid a CPU spin under contention; each wait is capped at 1ms and remaining budget.
            usleep(useconds_t(min(0.001, remaining) * 1_000_000))
        }
        defer { _ = flock(lock, LOCK_UN) }
        // Validate even an existing backup; never follow or replace a foreign object.
        try validateOptional("sessions.corrupt.json", in: dir)
        return try body(dir)
    }

    private func load(_ dir: Int32) throws -> [SessionRecord] {
        let fd: Int32
        do { fd = try ownedFile("sessions.json", in: dir, flags: O_RDONLY) }
        catch let error as POSIXError where error.code == .ENOENT { return [] }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Self.posixError() }
        guard info.st_size <= Self.maximumStateBytes else { throw Failure.tooLarge }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(fd, &chunk, min(chunk.count, Self.maximumStateBytes + 1 - data.count))
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw Self.posixError() }
            if count == 0 { break }
            data.append(contentsOf: chunk.prefix(count))
            guard data.count <= Self.maximumStateBytes else { throw Failure.tooLarge }
        }
        let decoder = JSONDecoder()
        let version: Version
        do { version = try decoder.decode(Version.self, from: data) }
        catch { throw Failure.corruptState }
        guard version.version == 1 else { throw Failure.unsupportedVersion }
        let envelope: Envelope
        do { envelope = try decoder.decode(Envelope.self, from: data) }
        catch { throw Failure.corruptState }
        guard Set(envelope.records.map(\.id)).count == envelope.records.count,
              envelope.records.allSatisfy({ !$0.sessionID.isEmpty && !$0.cwd.isEmpty }) else { throw Failure.corruptState }
        return ordered(envelope.records)
    }

    private func loadRecovering(_ dir: Int32) throws -> (records: [SessionRecord], recovered: Bool) {
        do { return (try load(dir), false) }
        catch Failure.corruptState {
            // A raw corrupt file may contain prompts/tool secrets. Preserve only a fixed-size,
            // redacted corruption marker, never the bytes. O_EXCL preserves the first marker.
            let fd = openat(dir, "sessions.corrupt.json", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd >= 0 {
                defer { close(fd) }
                guard fchmod(fd, 0o600) == 0 else { throw Self.posixError() }
                try writeAll(Data("{\"version\":1,\"reason\":\"corrupt-state\",\"rawBytesOmitted\":true}\n".utf8), to: fd)
                guard fsync(fd) == 0, fsync(dir) == 0 else { throw Self.posixError() }
            } else if errno != EEXIST { throw Self.posixError() }
            return ([], true)
        }
    }

    private func persist(_ records: [SessionRecord], in dir: Int32) throws {
        let data = try JSONEncoder().encode(Envelope(version: 1, records: ordered(records)))
        guard data.count <= Self.maximumStateBytes else { throw Failure.tooLarge }
        try validateOptional("sessions.json", in: dir)
        let name = ".sessions-\(UUID().uuidString).tmp"
        let fd = try ownedFile(name, in: dir, flags: O_WRONLY | O_CREAT | O_EXCL)
        defer { close(fd); _ = unlinkat(dir, name, 0) }
        try writeAll(data, to: fd)
        guard fsync(fd) == 0 else { throw Self.posixError() }
        guard renameat(dir, name, dir, "sessions.json") == 0 else { throw Self.posixError() }
        guard fsync(dir) == 0 else { throw Self.posixError() }
    }

    private func ordered(_ records: [SessionRecord]) -> [SessionRecord] {
        records.sorted {
            if $0.id.sessionID != $1.id.sessionID { return $0.id.sessionID < $1.id.sessionID }
            if $0.id.agentID == nil { return $1.id.agentID != nil }
            return ($0.id.agentID ?? "") < ($1.id.agentID ?? "")
        }
    }

    private func validateOptional(_ name: String, in dir: Int32) throws {
        do { let fd = try ownedFile(name, in: dir, flags: O_RDONLY); close(fd) }
        catch let error as POSIXError where error.code == .ENOENT { return }
    }

    private func ownedFile(_ name: String, in dir: Int32, flags: Int32) throws -> Int32 {
        let fd = openat(dir, name, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Self.posixError() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else {
            close(fd); throw Failure.unsafePath
        }
        guard fchmod(fd, 0o600) == 0 else { close(fd); throw Self.posixError() }
        return fd
    }

    private func openDirectory() throws -> Int32 {
        // Parent aliases are allowed (/tmp on macOS); every opened directory is validated.
        // Descriptor-relative operations never follow the owned leaf or state/lock symlinks.
        let parent = directory.deletingLastPathComponent().standardizedFileURL
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.posixError() }
        do {
            for name in parent.pathComponents.dropFirst() {
                if mkdirat(fd, name, 0o700) != 0 && errno != EEXIST { throw Self.posixError() }
                let next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                guard next >= 0 else { throw Self.posixError() }
                close(fd); fd = next
                var info = stat()
                guard fstat(fd, &info) == 0,
                      info.st_uid == 0 || info.st_uid == geteuid(),
                      info.st_mode & 0o022 == 0 || (info.st_uid == 0 && info.st_mode & S_ISVTX != 0) else { throw Failure.unsafePath }
            }
            let leaf = directory.lastPathComponent
            guard !leaf.isEmpty && leaf != "." && leaf != ".." && leaf != "/" else { throw Failure.unsafePath }
            if mkdirat(fd, leaf, 0o700) != 0 && errno != EEXIST { throw Self.posixError() }
            let owned = openat(fd, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard owned >= 0 else { throw Self.posixError() }
            var info = stat()
            guard fstat(owned, &info) == 0, info.st_uid == geteuid(), fchmod(owned, 0o700) == 0 else {
                close(owned); throw Failure.unsafePath
            }
            close(fd)
            return owned
        } catch { close(fd); throw error }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw Self.posixError() }
                offset += count
            }
        }
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
