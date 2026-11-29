import Foundation

/// Settings transformation only. No filesystem, logging, or executable discovery.
public struct HookConfiguration {
    public enum Operation { case install, uninstall }
    public enum Failure: Error { case invalidPath, invalidSettings }
    public struct Change {
        public let bytes: Data?
        public let isNoOp: Bool
        public let ownedCount: Int
    }
    public static let events = ["Notification", "Stop", "UserPromptSubmit", "SessionStart", "SessionEnd",
                                "PermissionRequest", "PostToolUse", "PostToolUseFailure"]
    public let command: String
    /// Exact commands written by withdrawn releases for this same helper; always removed, never retained.
    private let withdrawnCommands: Set<String>

    public init(helperPath: String) throws {
        guard helperPath.hasPrefix("/"), !helperPath.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              URL(fileURLWithPath: helperPath).standardizedFileURL.path == helperPath else { throw Failure.invalidPath }
        let quoted = "'" + helperPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        command = "\(quoted) \(ProductIdentity.ownedMarker) 2>/dev/null || true"
        withdrawnCommands = Set(ProductIdentity.withdrawnMarkers.map { "\(quoted) \($0) 2>/dev/null || true" })
    }

    /// Only our exact shell form is owned. In particular, markers embedded in user commands
    /// or exec-form hooks with an args array confer no ownership.
    public func owns(_ hook: [String: Any]) -> Bool {
        hook["type"] as? String == "command" && hook["command"] as? String == command && hook["args"] == nil
    }

    private func isWithdrawn(_ hook: [String: Any]) -> Bool {
        hook["type"] as? String == "command" && hook["args"] == nil &&
            (hook["command"] as? String).map(withdrawnCommands.contains) == true
    }

    private func canonicalMatcher(_ event: String) -> String? {
        if ["PermissionRequest", "PostToolUse", "PostToolUseFailure"].contains(event) { return ".*" }
        if event == "Notification" { return "permission_prompt|idle_prompt|agent_needs_input|input_elicitation|elicitation_dialog" }
        return nil
    }

    public func transform(_ original: Data?, operation: Operation) throws -> Change {
        var root: [String: Any] = [:]
        if let original {
            guard let object = try? JSONSerialization.jsonObject(with: original), let dictionary = object as? [String: Any] else {
                throw Failure.invalidSettings
            }
            root = dictionary
        }
        var hooks: [String: [[String: Any]]] = [:]
        if let value = root["hooks"] {
            guard let dictionary = value as? [String: [[String: Any]]] else { throw Failure.invalidSettings }
            hooks = dictionary
        }
        for groups in hooks.values {
            for group in groups {
                guard let entries = group["hooks"] as? [[String: Any]],
                      group["matcher"] == nil || group["matcher"] is String else { throw Failure.invalidSettings }
                for entry in entries {
                    guard let type = entry["type"] as? String, !type.isEmpty,
                          type != "command" || entry["command"] is String else { throw Failure.invalidSettings }
                }
            }
        }
        let before = root
        let canonicalEntry: [String: Any] = ["type": "command", "command": command, "async": true, "timeout": 2]
        var retained = Set<String>()
        // Keep the first owned entry in a canonical matcher group in place. Remove only
        // duplicates/obsolete placements; foreign entries and their group metadata stay put.
        for event in Array(hooks.keys) {
            let groups = hooks[event]!
            let matcher = canonicalMatcher(event)
            let cleaned = groups.compactMap { group -> [String: Any]? in
                let entries = group["hooks"] as! [[String: Any]]
                var changed = false
                let remaining = entries.compactMap { entry -> [String: Any]? in
                    if isWithdrawn(entry) { changed = true; return nil }
                    guard owns(entry) else { return entry }
                    changed = true
                    if operation == .install, Self.events.contains(event),
                       group["matcher"] as? String == matcher, retained.insert(event).inserted {
                        return canonicalEntry
                    }
                    return nil
                }
                guard changed else { return group }
                guard !remaining.isEmpty else { return nil }
                var next = group; next["hooks"] = remaining; return next
            }
            if cleaned.isEmpty && !groups.isEmpty { hooks.removeValue(forKey: event) }
            else { hooks[event] = cleaned }
        }
        if operation == .install {
            for event in Self.events where !retained.contains(event) {
                var group: [String: Any] = ["hooks": [canonicalEntry]]
                if let matcher = canonicalMatcher(event) { group["matcher"] = matcher }
                hooks[event, default: []].append(group)
            }
        }
        if root["hooks"] != nil || !hooks.isEmpty { root["hooks"] = hooks }
        let ownedCount = hooks.values.flatMap { $0 }.flatMap { $0["hooks"] as! [[String: Any]] }.filter(owns).count
        if NSDictionary(dictionary: root).isEqual(to: before) { return Change(bytes: original, isNoOp: true, ownedCount: ownedCount) }
        let bytes = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data([10])
        return Change(bytes: bytes, isNoOp: false, ownedCount: ownedCount)
    }
}
