import Foundation

/// Minimal hook projection. Raw messages, prompts, tool data and unknown fields are never retained.
public struct ClaudeEvent: Decodable, Equatable {
    public enum Kind: String, Codable {
        case userPromptSubmit = "UserPromptSubmit"
        case sessionStart = "SessionStart"
        case postToolUse = "PostToolUse"
        case postToolUseFailure = "PostToolUseFailure"
        case permissionRequest = "PermissionRequest"
        case notification = "Notification"
        case stop = "Stop"
        case sessionEnd = "SessionEnd"
        case unknown
    }

    public enum NotificationType: String, Codable {
        case permissionPrompt = "permission_prompt"
        case idlePrompt = "idle_prompt"
        case agentNeedsInput = "agent_needs_input"
        case inputElicitation = "input_elicitation"
        case unknown
    }

    public let sessionID: String
    public let cwd: String
    public let kind: Kind
    public let notificationType: NotificationType?
    public let agentID: String?
    public let parentSessionID: String?
    public let parentAgentID: String?
    public let processID: Int32?
    public let host: SessionHost?
    public let tty: String?
    public let backgroundTaskCount: Int?
    public let sessionCronCount: Int?

    public var identity: SessionIdentity {
        SessionIdentity(sessionID: agentID == nil ? sessionID : (parentSessionID ?? sessionID), agentID: agentID)
    }

    /// Nonempty arrays conservatively count opaque or paused background work.
    public var hasActiveBackgroundWork: Bool {
        (backgroundTaskCount ?? 0) > 0 || (sessionCronCount ?? 0) > 0
    }

    public init(sessionID: String, cwd: String, kind: Kind, notificationType: NotificationType? = nil,
                agentID: String? = nil, parentSessionID: String? = nil, parentAgentID: String? = nil,
                processID: Int32? = nil, host: SessionHost? = nil, tty: String? = nil,
                backgroundTaskCount: Int? = nil, sessionCronCount: Int? = nil) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.kind = kind
        self.notificationType = notificationType
        self.agentID = Self.nonempty(agentID)
        self.parentSessionID = Self.nonempty(parentSessionID)
        self.parentAgentID = Self.nonempty(parentAgentID)
        self.processID = processID.flatMap { $0 > 0 ? $0 : nil }
        self.host = host
        self.tty = Self.nonempty(tty)
        self.backgroundTaskCount = backgroundTaskCount.map { max(0, $0) }
        self.sessionCronCount = sessionCronCount.map { max(0, $0) }
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id", cwd, kind = "hook_event_name"
        case notificationType = "notification_type", agentID = "agent_id"
        case parentSessionID = "parent_session_id", parentAgentID = "parent_agent_id"
        case processID = "pid", host, tty
        case backgroundTasks = "background_tasks", sessionCrons = "session_crons"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func required(_ key: CodingKeys) throws -> String {
            let value = try values.decode(String.self, forKey: key)
            guard Self.nonempty(value) != nil else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "Required identifier is empty")
            }
            return value
        }
        func count(_ key: CodingKeys) throws -> Int? {
            guard values.contains(key), try !values.decodeNil(forKey: key) else { return nil }
            // JSONDecoder knows the array length; no element is deserialized or stored.
            return try values.nestedUnkeyedContainer(forKey: key).count
        }
        let notification = try values.decodeIfPresent(String.self, forKey: .notificationType)
        let host = try values.decodeIfPresent(String.self, forKey: .host)
        self.init(sessionID: try required(.sessionID), cwd: try required(.cwd),
                  kind: Kind(rawValue: try required(.kind)) ?? .unknown,
                  notificationType: notification.map {
                      $0 == "elicitation_dialog" ? .inputElicitation : (NotificationType(rawValue: $0) ?? .unknown)
                  },
                  agentID: try values.decodeIfPresent(String.self, forKey: .agentID),
                  parentSessionID: try values.decodeIfPresent(String.self, forKey: .parentSessionID),
                  parentAgentID: try values.decodeIfPresent(String.self, forKey: .parentAgentID),
                  processID: try values.decodeIfPresent(Int32.self, forKey: .processID),
                  host: host.flatMap(SessionHost.init(rawValue:)),
                  tty: try values.decodeIfPresent(String.self, forKey: .tty),
                  backgroundTaskCount: try count(.backgroundTasks), sessionCronCount: try count(.sessionCrons))
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}
