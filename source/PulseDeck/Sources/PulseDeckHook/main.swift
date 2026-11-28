import Foundation
import Darwin
import PulseDeckCore
import PulseDeckMac

private let maximumInputBytes = 1_048_576

private func stateDirectory() -> URL? {
    var arguments = Array(CommandLine.arguments.dropFirst())
    var directory = SessionStore.defaultDirectory
    var sawDirectory = false
    var sawMarker = false
    while !arguments.isEmpty {
        switch arguments.removeFirst() {
        case ProductIdentity.ownedMarker:
            guard !sawMarker else { return nil }
            sawMarker = true
        case "--state-directory":
            // Explicit test/diagnostic override only; installed commands use the default.
            guard !sawDirectory, let path = arguments.first, path.hasPrefix("/"), path != "/" else { return nil }
            directory = URL(fileURLWithPath: path, isDirectory: true)
            sawDirectory = true
            arguments.removeFirst()
        default: return nil
        }
    }
    return directory
}

private func eventFromStdin() -> ClaudeEvent? {
    let fd = STDIN_FILENO
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
    defer { _ = fcntl(fd, F_SETFL, flags) }
    let deadline = ProcessInfo.processInfo.systemUptime + 0.750
    var data = Data()
    var bytes = [UInt8](repeating: 0, count: 8192)
    while ProcessInfo.processInfo.systemUptime < deadline {
        let count = Darwin.read(fd, &bytes, min(bytes.count, maximumInputBytes + 1 - data.count))
        if count > 0 {
            data.append(contentsOf: bytes.prefix(count))
            guard data.count <= maximumInputBytes else { return nil }
        } else if count == 0 {
            // JSONDecoder retains only ClaudeEvent's minimal projection, not the raw body.
            return try? JSONDecoder().decode(ClaudeEvent.self, from: data)
        } else if errno == EAGAIN || errno == EWOULDBLOCK {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return nil }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let result = poll(&descriptor, 1, Int32(ceil(remaining * 1000)))
            if result < 0 && errno != EINTR { return nil }
        } else if errno != EINTR { return nil }
    }
    return nil
}

private func bestEffort() {
    guard let directory = stateDirectory(), let event = eventFromStdin(), event.kind != .unknown,
          event.kind != .notification || (event.notificationType != nil && event.notificationType != .unknown) else { return }
    guard let store = try? SessionStore(directory: directory) else { return }
    try? store.update(event, at: Date(), metadata: ClaudeHostResolver.resolve())
}

// No hook decision/output, diagnostics, subprocesses or automatic resumption, even on failure.
bestEffort()
exit(0)
