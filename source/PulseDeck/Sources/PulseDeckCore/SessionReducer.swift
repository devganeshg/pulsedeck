import Foundation

/// Value-only state machine. No clocks, process probes, persistence, notifications or UI side effects.
public struct SessionReducer {
    public private(set) var records: [SessionIdentity: SessionRecord]

    public init(records: [SessionIdentity: SessionRecord] = [:]) {
        self.records = records
    }

    public mutating func apply(_ event: ClaudeEvent, at: Date) {
        let nextState: SessionState?
        switch event.kind {
        case .userPromptSubmit, .sessionStart, .postToolUse, .postToolUseFailure:
            nextState = .running
        case .permissionRequest:
            nextState = .waitingForPermission
        case .notification:
            switch event.notificationType {
            case .permissionPrompt: nextState = .waitingForPermission
            case .idlePrompt, .agentNeedsInput, .inputElicitation: nextState = .waitingForReply
            case .unknown, nil: return
            }
        case .stop:
            nextState = event.hasActiveBackgroundWork ? .running : .waitingForReply
        case .sessionEnd:
            nextState = nil
        case .unknown:
            return
        }

        let previous = records[event.identity]
        // Epoch zero and negative dates are valid. No numeric sentinel for missing timestamps.
        guard previous.map({ at >= $0.lastActivityAt }) ?? true else { return }
        var record = previous ?? SessionRecord(event: event, state: nextState ?? .running, at: at)
        record.sessionID = event.sessionID
        record.parentSessionID = event.parentSessionID ?? record.parentSessionID
        record.parentAgentID = event.parentAgentID ?? record.parentAgentID
        record.cwd = event.cwd
        record.host = event.host ?? record.host
        record.processID = event.processID ?? record.processID
        record.tty = event.tty ?? record.tty
        record.lastActivityAt = at

        if let nextState {
            if record.state != nextState || record.liveness == .ended || record.liveness == .confirmedDead {
                record.state = nextState
                record.stateChangedAt = at
            }
            // Hook activity cannot establish local process liveness, but it supersedes an old end.
            if record.liveness == .ended || record.liveness == .confirmedDead {
                record.liveness = .unknown
                record.livenessChangedAt = nil
            }
        } else if record.liveness != .ended {
            record.liveness = .ended
            record.livenessChangedAt = at
        }
        records[event.identity] = record

        if event.kind == .sessionEnd && event.agentID == nil {
            for (id, var child) in records where id.sessionID == event.sessionID && id.agentID != nil
                && child.lastActivityAt <= at && child.liveness != .ended {
                child.liveness = .ended
                child.livenessChangedAt = at
                records[id] = child
            }
        }
    }

    /// Actionable-only ordering, independent of dictionary iteration and duplicate activity.
    public var waitingRecords: [SessionRecord] {
        records.values.filter(\.isWaiting).sorted { lhs, rhs in
            if lhs.state != rhs.state { return lhs.state == .waitingForPermission }
            if lhs.stateChangedAt != rhs.stateChangedAt { return lhs.stateChangedAt > rhs.stateChangedAt }
            if lhs.id.sessionID != rhs.id.sessionID { return lhs.id.sessionID < rhs.id.sessionID }
            switch (lhs.id.agentID, rhs.id.agentID) {
            case (nil, .some): return true
            case (.some(let left), .some(let right)): return left < right
            default: return false
            }
        }
    }
}
