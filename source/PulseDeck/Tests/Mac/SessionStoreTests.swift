import Foundation
import Darwin
import PulseDeckCore
@testable import PulseDeckMac

func expectStore(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    let result = try condition()
    try expect(result, message)
}

func withSessionDirectory(_ body: (URL) throws -> Void) throws {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!)
        .appendingPathComponent("pulsedeck-session-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root.appendingPathComponent("owned"))
}

func sessionEvent(_ id: String = "s", _ kind: ClaudeEvent.Kind = .stop) -> ClaudeEvent {
    ClaudeEvent(sessionID: id, cwd: "/fixture/project", kind: kind)
}

private func mustThrow(_ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw TestFailure(description: "Expected operation to refuse unsafe input")
}

func sessionStateFileStamp(_ directory: URL) throws -> (inode: ino_t, seconds: Int, nanoseconds: Int) {
    var info = stat()
    try expectStore(lstat(directory.appendingPathComponent("sessions.json").path, &info) == 0, "state file exists")
    return (info.st_ino, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
}

func testStoreRefreshNoOpPreservesStateFile() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let start = Date(timeIntervalSince1970: 1_000)
        try store.update(sessionEvent("z"), at: start)
        try store.update(ClaudeEvent(sessionID: "a", cwd: "/fixture", kind: .stop, agentID: "child"), at: start)
        try store.update(sessionEvent("a"), at: start)
        let expected = try store.read()
        let before = try sessionStateFileStamp(directory)
        for offset in 1...3 {
            try expectStore(try store.refresh(at: start.addingTimeInterval(Double(offset))) == expected, "no-op returns ordered records unchanged")
            try expectStore(try sessionStateFileStamp(directory) == before, "no-op refresh preserves state inode and nanosecond mtime")
        }
    }
}

func testStoreRefreshMissingStateRemainsAbsent() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        for _ in 0..<2 {
            try expectStore(try store.refresh(at: Date()).isEmpty, "missing state refresh is empty")
            try expectStore(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("sessions.json").path), "missing state no-op creates no state file")
        }
        try expectStore(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("sessions.corrupt.json").path), "missing state is not corruption")
    }
}

func testStoreRefreshCleanupPersistsOnce() throws {
    for retainActive in [false, true] {
        try withSessionDirectory { directory in
            let store = try SessionStore(directory: directory)
            let start = Date(timeIntervalSince1970: 1_000)
            try store.update(sessionEvent("expired", .sessionEnd), at: start)
            if retainActive { try store.update(sessionEvent("retained"), at: start) }
            let before = try sessionStateFileStamp(directory)
            let at = start.addingTimeInterval(86400)
            let cleaned = try store.refresh(at: at)
            try expectStore(cleaned.map(\.sessionID) == (retainActive ? ["retained"] : []), "cleanup removes expired record")
            try expectStore(try store.read() == cleaned, "cleanup persists even when result is empty")
            let persisted = try sessionStateFileStamp(directory)
            try expectStore(persisted.inode != before.inode, "changed cleanup replaces state")
            try expectStore(try store.refresh(at: at.addingTimeInterval(1)) == cleaned, "later cleanup is unchanged")
            try expectStore(try sessionStateFileStamp(directory) == persisted, "cleanup persists once, not on subsequent no-op refresh")
        }
    }
}

func testStoreRefreshLivenessChangePersistsOnce() throws {
    try withSessionDirectory { directory in
        var liveness = SessionLiveness.alive
        let store = try SessionStore(directory: directory, processLiveness: { _ in liveness })
        let start = Date(timeIntervalSince1970: 1_000)
        try store.update(sessionEvent(), at: start, metadata: ClaudeHostMetadata(processID: 123))
        let before = try sessionStateFileStamp(directory)
        liveness = .confirmedDead
        let at = start.addingTimeInterval(10)
        let changed = try store.refresh(at: at)
        try expectStore(changed.count == 1 && changed.first?.liveness == .confirmedDead && changed.first?.livenessChangedAt == at, "same-count liveness change is detected")
        try expectStore(try store.read() == changed, "liveness change persisted")
        let persisted = try sessionStateFileStamp(directory)
        try expectStore(persisted.inode != before.inode, "liveness change replaces state")
        try expectStore(try store.refresh(at: at.addingTimeInterval(1)) == changed, "confirmation remains stable")
        try expectStore(try sessionStateFileStamp(directory) == persisted, "unchanged liveness does not rewrite state")
    }
}

func testStoreRefreshCorruptRecoveryPersistsEmptyOnce() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let state = directory.appendingPathComponent("sessions.json")
        let marker = directory.appendingPathComponent("sessions.corrupt.json")
        let expectedMarker = Data("{\"version\":1,\"reason\":\"corrupt-state\",\"rawBytesOmitted\":true}\n".utf8)
        for corrupt in ["{secret-body-DO-NOT-COPY", "broken-again-SECRET"] {
            try Data(corrupt.utf8).write(to: state)
            try mustThrow { _ = try store.read() }
            try expectStore(try store.refresh(at: Date()).isEmpty, "corrupt refresh recovers empty")
            try expectStore(try store.read().isEmpty, "empty recovery replaces corrupt state with valid envelope")
            try expectStore(try Data(contentsOf: marker) == expectedMarker, "only the fixed redacted marker is preserved")
            let attrs = try FileManager.default.attributesOfItem(atPath: marker.path)
            try expectStore((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "recovery marker is private")
            let persisted = try sessionStateFileStamp(directory)
            try expectStore(try store.refresh(at: Date()).isEmpty, "recovered empty state remains readable")
            try expectStore(try sessionStateFileStamp(directory) == persisted, "empty recovery persists once, including when marker already exists")
        }
    }
}

func testStoreRoundTripEnvelopeAndIdentity() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let at = Date(timeIntervalSince1970: 100)
        try store.update(sessionEvent("a:b"), at: at)
        try store.update(ClaudeEvent(sessionID: "a", cwd: "/fixture", kind: .stop, agentID: "b"), at: at)
        let records = try store.read()
        try expectStore(records.count == 2 && records.allSatisfy { $0.state == .waitingForReply }, "structural identities survive persistence")
        let data = try Data(contentsOf: directory.appendingPathComponent("sessions.json"))
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        try expectStore(json["version"] as? Int == 1 && (json["records"] as? [Any])?.count == 2, "versioned records array, not keyed dictionary")
        try expectStore(try SessionStore(directory: directory).read() == records, "reopen round trip")
    }
}

func testStorePermissionsAndStableLock() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        try store.update(sessionEvent(), at: Date())
        var first = stat(); var next = stat()
        let lock = directory.appendingPathComponent(".sessions.lock").path
        try expectStore(lstat(lock, &first) == 0, "stable lock exists")
        try store.update(sessionEvent("second"), at: Date())
        try expectStore(lstat(lock, &next) == 0 && first.st_ino == next.st_ino, "state replacement does not replace lock")
        for (path, mode) in [(directory.path, 0o700), (directory.appendingPathComponent("sessions.json").path, 0o600), (lock, 0o600)] {
            var info = stat()
            try expectStore(lstat(path, &info) == 0 && info.st_mode & 0o777 == mode_t(mode) && info.st_uid == geteuid(), "private owned file: \(path)")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try expectStore(!files.contains { $0.hasSuffix(".tmp") }, "no temporary files left behind")
    }
}

func testStoreRefusesSymlinksAndHardLinks() throws {
    try withSessionDirectory { directory in
        let foreign = directory.deletingLastPathComponent().appendingPathComponent("foreign")
        try Data("untouched".utf8).write(to: foreign)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: directory.deletingLastPathComponent())
        try mustThrow { _ = try SessionStore(directory: directory) }
        try FileManager.default.removeItem(at: directory)
        let store = try SessionStore(directory: directory)
        for name in ["sessions.json", ".sessions.lock", "sessions.corrupt.json"] {
            let file = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: foreign)
            try mustThrow { try store.update(sessionEvent(), at: Date()) }
            try FileManager.default.removeItem(at: file)
        }
        let state = directory.appendingPathComponent("sessions.json")
        try FileManager.default.linkItem(at: foreign, to: state)
        try mustThrow { try store.update(sessionEvent(), at: Date()) }
        try expectStore(try String(contentsOf: foreign) == "untouched", "foreign data untouched")
    }
}

func testStoreDirectoryFailureAndParentPermissions() throws {
    try withSessionDirectory { directory in
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: parent.path)
        _ = try SessionStore(directory: directory)
        let attributes = try FileManager.default.attributesOfItem(atPath: parent.path)
        try expectStore((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o750, "never chmod parents")
        try FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        try mustThrow { _ = try SessionStore(directory: directory) }
    }
}

func testStoreLockDeadline() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        _ = try store.read()
        let fd = open(directory.appendingPathComponent(".sessions.lock").path, O_RDWR)
        defer { close(fd) }
        try expectStore(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0, "hold lock independently")
        let start = ProcessInfo.processInfo.systemUptime
        try mustThrow { try store.update(sessionEvent(), at: Date()) }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        try expectStore(elapsed >= 0.48 && elapsed < 0.75, "500ms deadline plus scheduler allowance, got \(elapsed)")
    }
}

func testStoreCorruptRecoveryIsPrivateBoundedAndRedacted() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let state = directory.appendingPathComponent("sessions.json")
        try Data("{secret-body-DO-NOT-COPY".utf8).write(to: state)
        try mustThrow { _ = try store.read() }
        try store.update(sessionEvent(), at: Date())
        let backup = directory.appendingPathComponent("sessions.corrupt.json")
        let first = try Data(contentsOf: backup)
        try expectStore(!String(decoding: first, as: UTF8.self).contains("secret-body"), "corrupt bytes never copied into backup")
        try Data("broken-again".utf8).write(to: state)
        try store.update(sessionEvent("second"), at: Date())
        try expectStore(try Data(contentsOf: backup) == first, "one bounded backup never overwritten")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try expectStore(files.filter { $0.contains("corrupt") }.count == 1, "single corrupt marker")
        let attrs = try FileManager.default.attributesOfItem(atPath: backup.path)
        try expectStore((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "private backup")
    }
}

func testStoreReadBoundsAndFutureVersion() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let state = directory.appendingPathComponent("sessions.json")
        try Data(repeating: 32, count: 10 * 1_048_576 + 1).write(to: state)
        try mustThrow { _ = try store.read() }
        try mustThrow { try store.update(sessionEvent(), at: Date()) }
        let future = Data("{\"version\":2,\"records\":[]}".utf8)
        try future.write(to: state)
        try mustThrow { try store.update(sessionEvent(), at: Date()) }
        try expectStore(try Data(contentsOf: state) == future, "future versions never reset")
        let futureShape = Data("{\"version\":99,\"records\":{\"future_shape\":true}}".utf8)
        try futureShape.write(to: state)
        try mustThrow { try store.update(sessionEvent(), at: Date()) }
        try expectStore(try Data(contentsOf: state) == futureShape, "version checked before attempting current record schema")
    }
}

func testStoreUnknownExpiryAndPureRead() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let start = Date(timeIntervalSince1970: 1_000)
        try store.update(sessionEvent(), at: start)
        let records = try store.read()
        try expectStore(records.first?.liveness == .unknown && records.first?.processID == nil, "missing PID is unknown, never dead")
        try expectStore(try store.refresh(at: start.addingTimeInterval(7 * 86400 - 1)).count == 1, "unknown retained before seven days")
        try expectStore(try store.read().count == 1, "plain read never expires using wall clock")
        try expectStore(try store.refresh(at: start.addingTimeInterval(7 * 86400)).isEmpty, "unknown expires at seven days")
    }
}

func testStoreEndedAndDeadUseFirstConfirmation() throws {
    try withSessionDirectory { directory in
        let start = Date(timeIntervalSince1970: 1_000)
        let store = try SessionStore(directory: directory, processLiveness: { _ in .confirmedDead })
        try store.update(sessionEvent("ended", .sessionEnd), at: start)
        try store.update(sessionEvent("dead"), at: start, metadata: ClaudeHostMetadata(processID: 123))
        let first = try store.refresh(at: start.addingTimeInterval(23 * 3600))
        try expectStore(first.count == 2 && first.allSatisfy { $0.livenessChangedAt == start }, "repeat confirmation never resets clock")
        try expectStore(try store.refresh(at: start.addingTimeInterval(86400)).isEmpty, "24h after first end/death")
    }
}

func testStoreAliveAndUntrustedPID() throws {
    try withSessionDirectory { directory in
        let start = Date(timeIntervalSince1970: 1_000)
        let store = try SessionStore(directory: directory, processLiveness: { _ in .alive })
        try store.update(sessionEvent("alive"), at: start, metadata: ClaudeHostMetadata(processID: 123))
        try store.update(ClaudeEvent(sessionID: "spoof", cwd: "/fixture", kind: .stop, processID: getpid()), at: start)
        let records = try store.refresh(at: start.addingTimeInterval(100 * 86400))
        try expectStore(records.count == 1 && records.first?.id.sessionID == "alive", "alive never age-evicts, payload PID not trusted")
        try expectStore(SessionStore.localProcessLiveness(getpid()) == .alive, "kill-zero current PID alive")
        try expectStore(SessionStore.localProcessLiveness(0) == .unknown && SessionStore.localProcessLiveness(-1) == .unknown, "invalid PID never probed")
    }
}

func testStoreClearWaitingRemovesOnlyShownWaitsStillCurrent() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let t = Date(timeIntervalSince1970: 1_000)
        try store.update(sessionEvent("waiting-a"), at: t)
        try store.update(sessionEvent("waiting-b"), at: t)
        try store.update(sessionEvent("running", .userPromptSubmit), at: t)
        try store.update(sessionEvent("changed"), at: t)
        let shown = try store.read()
        // "changed" resumes after the UI snapshot but before Clear all is pressed.
        try store.update(sessionEvent("changed", .userPromptSubmit), at: t.addingTimeInterval(1))
        let removed = try store.clearWaiting(matching: shown.filter(\.isWaiting), at: t.addingTimeInterval(2))
        try expectStore(removed == 2, "Exactly the still-current shown waits are removed")
        try expectStore(Set(try store.read().map(\.sessionID)) == ["running", "changed"],
            "Running sessions and sessions that resumed meanwhile are preserved")
        try expectStore(try store.clearWaiting(matching: [], at: t) == 0, "Clearing nothing is a no-op")
    }
}

func testStoreClearedSessionReappearsOnNewWait() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let t = Date(timeIntervalSince1970: 1_000)
        try store.update(sessionEvent("s"), at: t)
        _ = try store.clearWaiting(matching: try store.read(), at: t)
        try expectStore(try store.read().isEmpty, "Cleared")
        try store.update(sessionEvent("s"), at: t.addingTimeInterval(60))
        try expectStore(try store.read().filter(\.isWaiting).count == 1, "A genuinely new wait is shown again")
    }
}

func testStoreIngestCleansUpAndUnknownNoOp() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let start = Date(timeIntervalSince1970: 1_000)
        try store.update(sessionEvent("old"), at: start)
        try store.update(sessionEvent("new"), at: start.addingTimeInterval(8 * 86400))
        try expectStore(try store.read().map(\.sessionID) == ["new"], "ingestion also cleans old records")
        try store.update(sessionEvent("unknown", .unknown), at: start.addingTimeInterval(8 * 86400))
        try expectStore(try store.read().count == 1, "unknown event adds nothing")
    }
}
