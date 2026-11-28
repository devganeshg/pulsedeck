import Foundation

/// Structural identity avoids delimiter collisions and never groups sessions by project basename.
public struct SessionIdentity: Hashable, Codable {
    /// Root/parent session scope. The actual originating session ID is also retained in the record.
    public let sessionID: String
    public let agentID: String?

    public init(sessionID: String, agentID: String? = nil) {
        self.sessionID = sessionID
        self.agentID = agentID
    }
}

/// The three approved presentation states; end/death is lifecycle, not another UI state.
public enum SessionState: String, Codable {
    case running, waitingForPermission, waitingForReply
}

public enum SessionLiveness: String, Codable {
    case unknown, alive, confirmedDead, ended
}

/// Allowlisted host identity, not a raw title, message or command-derived label.
public enum SessionHost: String, Codable {
    case visualStudioCode = "vscode"
    case terminal
    case iTerm2 = "iterm2"
}

public struct SessionRecord: Identifiable, Codable, Equatable {
    public let id: SessionIdentity
    public internal(set) var sessionID: String
    public internal(set) var agentID: String?
    public internal(set) var parentSessionID: String?
    public internal(set) var parentAgentID: String?
    public internal(set) var cwd: String
    public internal(set) var state: SessionState
    public internal(set) var stateChangedAt: Date
    public internal(set) var lastActivityAt: Date
    public var host: SessionHost?
    public var processID: Int32?
    public var tty: String?
    public var liveness: SessionLiveness
    public var livenessChangedAt: Date?

    public var displayName: String {
        let basename = URL(fileURLWithPath: cwd).lastPathComponent
        let parentScope = id.sessionID == sessionID ? "" : " · \(id.sessionID)"
        return "\(basename.isEmpty ? cwd : basename) · \(sessionID)" + parentScope + (agentID.map { " · \($0)" } ?? "")
    }

    public var isWaiting: Bool {
        liveness != .ended && liveness != .confirmedDead && state != .running
    }

    public init(event: ClaudeEvent, state: SessionState, at: Date) {
        id = event.identity
        sessionID = event.sessionID
        agentID = event.agentID
        parentSessionID = event.parentSessionID
        parentAgentID = event.parentAgentID
        cwd = event.cwd
        self.state = state
        stateChangedAt = at
        lastActivityAt = at
        host = event.host
        processID = event.processID
        tty = event.tty
        liveness = .unknown
        livenessChangedAt = nil
    }
}
