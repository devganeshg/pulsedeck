import Foundation
import Dispatch
import Darwin
import PulseDeckCore
@testable import PulseDeckMac

private func hookURL() -> URL {
    URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("pulsedeck-hook")
}

private func hook(_ directory: URL, input: FileHandle, arguments: [String] = [], environment: [String: String]? = nil) throws -> (Process, Pipe, Pipe) {
    let process = Process()
    process.executableURL = hookURL()
    process.arguments = ["--state-directory", directory.path] + arguments
    process.environment = environment ?? ["TMPDIR": ProcessInfo.processInfo.environment["TMPDIR"]!, "TERM_PROGRAM": "vscode"]
    let output = Pipe(); let error = Pipe()
    process.standardInput = input; process.standardOutput = output; process.standardError = error
    try process.run()
    return (process, output, error)
}

private func finished(_ child: (Process, Pipe, Pipe)) throws {
    child.0.waitUntilExit()
    try expect(child.0.terminationStatus == 0, "helper always exits zero")
    try expect(child.1.fileHandleForReading.readDataToEndOfFile().isEmpty, "stdout empty")
    try expect(child.2.fileHandleForReading.readDataToEndOfFile().isEmpty, "stderr empty")
}

private func inputFile(_ directory: URL, _ data: Data) throws -> FileHandle {
    let path = directory.deletingLastPathComponent().appendingPathComponent("input-\(UUID().uuidString)")
    try data.write(to: path)
    return try FileHandle(forReadingFrom: path)
}

private func payload(_ id: String) -> Data {
    Data("{\"session_id\":\"\(id)\",\"cwd\":\"/fixture/project\",\"hook_event_name\":\"Stop\",\"pid\":1,\"host\":\"terminal\",\"prompt\":\"SECRET-NEVER-PERSIST\",\"tool_input\":{\"token\":\"SECRET-NEVER-PERSIST\"}}".utf8)
}

func testHookProjectsPayloadAndOwnedMarker() throws {
    try withSessionDirectory { directory in
        let input = try inputFile(directory, payload("one")); defer { try? input.close() }
        try finished(hook(directory, input: input, arguments: ["--pulsedeck-owned=v1"]))
        let records = try SessionStore(directory: directory).read()
        try expect(records.count == 1 && records.first?.state == .waitingForReply, "helper persists projected event")
        try expect(records.first?.host == .visualStudioCode && records.first?.processID == nil && records.first?.liveness == .unknown, "allowlisted display hint, no payload/helper PID")
        for path in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let data = try Data(contentsOf: path)
            try expect(!String(decoding: data, as: UTF8.self).contains("SECRET-NEVER-PERSIST"), "no raw secret persisted")
        }
    }
}

func testHookRejectsMalformedOversizeAndUnknownSilently() throws {
    for data in [Data(), Data("bad-secret".utf8), Data("{}".utf8), Data("{\"session_id\":\"x\",\"cwd\":\"/x\",\"hook_event_name\":\"Future\"}".utf8), Data(repeating: 65, count: 1_048_577), payload("x") + Data(repeating: 32, count: 1_048_576)] {
        try withSessionDirectory { directory in
            let input = try inputFile(directory, data); defer { try? input.close() }
            try finished(hook(directory, input: input))
            try expect(!FileManager.default.fileExists(atPath: directory.path), "rejected payload creates no state")
        }
    }
    try withSessionDirectory { directory in
        let input = try inputFile(directory, payload("x")); defer { try? input.close() }
        try finished(hook(directory, input: input, arguments: ["--pulsedeck-owned=v3"]))
        try expect(!FileManager.default.fileExists(atPath: directory.path), "unknown arguments cause no side effects")
    }
}

func testHookExactInputLimitAndUnsafeStoreAreSilent() throws {
    try withSessionDirectory { directory in
        var data = payload("exact-limit")
        data.append(Data(repeating: 32, count: 1_048_576 - data.count))
        let input = try inputFile(directory, data); defer { try? input.close() }
        try finished(hook(directory, input: input))
        try expectStore(try SessionStore(directory: directory).read().count == 1, "exactly 1MiB is accepted; limit+1 rejected separately")
    }
    try withSessionDirectory { directory in
        let foreign = directory.deletingLastPathComponent().appendingPathComponent("foreign")
        try Data("SECRET-FOREIGN".utf8).write(to: foreign)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: foreign)
        let input = try inputFile(directory, payload("unsafe")); defer { try? input.close() }
        try finished(hook(directory, input: input))
        try expectStore(try String(contentsOf: foreign) == "SECRET-FOREIGN", "helper refuses unsafe destination silently")
    }
}

func testHookStdinDeadlineAndLockedFailure() throws {
    try withSessionDirectory { directory in
        let pipe = Pipe()
        let start = ProcessInfo.processInfo.systemUptime
        let child = try hook(directory, input: pipe.fileHandleForReading)
        defer { try? pipe.fileHandleForWriting.close() }
        try finished(child)
        try expect(ProcessInfo.processInfo.systemUptime - start < 1.5, "open stdin cannot hang helper")
        try expect(!FileManager.default.fileExists(atPath: directory.path), "timeout produces no state")
        let store = try SessionStore(directory: directory)
        _ = try store.read()
        let fd = open(directory.appendingPathComponent(".sessions.lock").path, O_RDWR)
        defer { close(fd) }
        try expect(flock(fd, LOCK_EX | LOCK_NB) == 0, "hold helper lock")
        let input = try inputFile(directory, payload("blocked")); defer { try? input.close() }
        let lockedStart = ProcessInfo.processInfo.systemUptime
        try finished(hook(directory, input: input))
        try expect(ProcessInfo.processInfo.systemUptime - lockedStart < 0.75, "lock failure bounded and silent")
    }
}

private final class ReaderState: @unchecked Sendable {
    let lock = NSLock()
    var done = false
    var torn = false
    var reads = 0
}

func testHookFiftyConcurrentProcessesAndAtomicReaders() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        try store.update(sessionEvent("seed"), at: Date())
        var children: [(Process, Pipe, Pipe)] = []
        var inputs: [Pipe] = []
        for index in 0..<50 {
            let pipe = Pipe()
            children.append(try hook(directory, input: pipe.fileHandleForReading))
            inputs.append(pipe)
            pipe.fileHandleForWriting.write(payload("process-\(index)"))
        }
        let state = ReaderState()
        let reader = DispatchGroup()
        reader.enter()
        DispatchQueue.global().async {
            defer { reader.leave() }
            while true {
                state.lock.lock(); let done = state.done; state.lock.unlock()
                if done { break }
                do {
                    let data = try Data(contentsOf: directory.appendingPathComponent("sessions.json"))
                    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    state.lock.lock()
                    state.torn = state.torn || json?["records"] == nil
                    state.reads += 1
                    state.lock.unlock()
                } catch { state.lock.lock(); state.torn = true; state.lock.unlock() }
            }
        }
        let start = ProcessInfo.processInfo.systemUptime
        for pipe in inputs { try pipe.fileHandleForWriting.close() }
        for child in children { try finished(child) }
        state.lock.lock(); state.done = true; state.lock.unlock()
        try expect(reader.wait(timeout: .now() + 2) == .success, "reader finishes")
        try expect(!state.torn && state.reads > 0, "external readers never see torn JSON")
        let records = try store.read()
        try expect(records.count == 51 && Set(records.map(\.sessionID)).count == 51, "all 50 simultaneous helper processes preserved, got \(records.count)")
        try expect(ProcessInfo.processInfo.systemUptime - start < 3, "process contention finishes within bounded practical budget")
    }
}

func testHostResolverAllowlistAndNoPIDGuessing() throws {
    for (name, host) in [("vscode", SessionHost.visualStudioCode), ("Apple_Terminal", .terminal), ("iTerm.app", .iTerm2)] {
        let metadata = ClaudeHostResolver.resolve(environment: ["TERM_PROGRAM": name, "CLAUDE_PID": "1", "PPID": "1", "IDE_AUTH_TOKEN": "secret"])
        try expect(metadata.host == host && metadata.processID == nil && metadata.tty == nil, "no ancestry/token/PID guessing")
    }
    for name in ["", "Terminal", "iterm2", "$(touch /bad)", "unknown"] {
        try expect(ClaudeHostResolver.resolve(environment: ["TERM_PROGRAM": name]).host == nil, "strict allowlist")
    }
    try expect(ClaudeHostMetadata(processID: -1).processID == nil, "invalid trusted PID rejected")
}
