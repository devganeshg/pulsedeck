import Foundation
import PulseDeckCore

/// Metadata supplied by a trusted local caller, never by hook JSON.
public struct ClaudeHostMetadata {
    public let host: SessionHost?
    public let processID: Int32?
    public let tty: String?

    public init(host: SessionHost? = nil, processID: Int32? = nil, tty: String? = nil) {
        self.host = host
        self.processID = processID.flatMap { $0 > 0 ? $0 : nil }
        self.tty = tty
    }
}

public enum ClaudeHostResolver {
    /// TERM_PROGRAM is only a display hint. Neither it nor a hook ancestor proves a Claude PID.
    /// Deliberately reads no IDE lock files/auth tokens and executes no external commands.
    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment) -> ClaudeHostMetadata {
        let host: SessionHost?
        switch environment["TERM_PROGRAM"] {
        case "vscode": host = .visualStudioCode
        case "Apple_Terminal": host = .terminal
        case "iTerm.app": host = .iTerm2
        default: host = nil
        }
        return ClaudeHostMetadata(host: host)
    }
}
