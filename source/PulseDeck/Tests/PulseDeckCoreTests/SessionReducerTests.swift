import Foundation
import PulseDeckCore

private func sessionTime(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
private let parentIdentity = SessionIdentity(sessionID: "s1")

private func sessionEvent(_ kind: ClaudeEvent.Kind, notification: ClaudeEvent.NotificationType? = nil,
                          id: String = "s1", cwd: String = "/work/project", agent: String? = nil) -> ClaudeEvent {
    ClaudeEvent(sessionID: id, cwd: cwd, kind: kind, notificationType: notification, agentID: agent)
}

func testSessionRunningEventsResumeEveryWait() throws {
    for waiting in [sessionEvent(.permissionRequest), sessionEvent(.stop)] {
        for resume in [ClaudeEvent.Kind.userPromptSubmit, .sessionStart, .postToolUse, .postToolUseFailure] {
            var reducer = SessionReducer()
            reducer.apply(waiting, at: sessionTime(0))
            reducer.apply(sessionEvent(resume), at: sessionTime(1))
            try expect(reducer.records[parentIdentity]?.state == .running, "Every supported activity event resumes either wait")
            try expect(reducer.records[parentIdentity]?.stateChangedAt == sessionTime(1), "Resume is a new transition")
            try expect(reducer.waitingRecords.isEmpty, "Running sessions are not actionable")
        }
    }
}

func testSessionNotificationTransitions() throws {
    let notifications: [(ClaudeEvent.NotificationType, SessionState)] = [
        (.permissionPrompt, .waitingForPermission), (.idlePrompt, .waitingForReply),
        (.agentNeedsInput, .waitingForReply), (.inputElicitation, .waitingForReply)
    ]
    for (notification, state) in notifications {
        var reducer = SessionReducer()
        reducer.apply(sessionEvent(.notification, notification: notification), at: sessionTime(0))
        try expect(reducer.records[parentIdentity]?.state == state, "Supported notification class maps to an approved UI state")
    }
}

func testSessionPermissionThenToolCompletionReturnsToRunning() throws {
    var reducer = SessionReducer()
    reducer.apply(try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"PermissionRequest","tool_input":{"command":"SECRET"}}"#), at: sessionTime(10))
    try expect(reducer.records[parentIdentity]?.state == .waitingForPermission, "Permission waits immediately")
    reducer.apply(try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"PostToolUse"}"#), at: sessionTime(11))
    try expect(reducer.records[parentIdentity]?.state == .running, "Approval and tool completion clear permission wait")
}

func testSessionStopAndIdleDeduplicateWait() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.stop), at: sessionTime(0))
    reducer.apply(sessionEvent(.notification, notification: .idlePrompt), at: sessionTime(10))
    reducer.apply(sessionEvent(.stop), at: sessionTime(11))
    let record = reducer.records[parentIdentity]
    try expect(record?.state == .waitingForReply && record?.stateChangedAt == sessionTime(0), "Consecutive Stop/idle waits share one notification transition")
    try expect(record?.lastActivityAt == sessionTime(11), "Duplicate waits still refresh retention activity")
}

func testSessionPermissionDuplicatesAndReentry() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.permissionRequest), at: sessionTime(0))
    reducer.apply(sessionEvent(.notification, notification: .permissionPrompt), at: sessionTime(1))
    try expect(reducer.records[parentIdentity]?.stateChangedAt == sessionTime(0), "Permission duplicate leaves transition timestamp intact")
    reducer.apply(sessionEvent(.postToolUse), at: sessionTime(2))
    reducer.apply(sessionEvent(.permissionRequest), at: sessionTime(3))
    try expect(reducer.records[parentIdentity]?.stateChangedAt == sessionTime(3), "Returning to a wait after running permits a new notification")
}

func testSessionWaitReasonChangeIsTransition() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.stop), at: sessionTime(0))
    reducer.apply(sessionEvent(.permissionRequest), at: sessionTime(1))
    try expect(reducer.records[parentIdentity]?.state == .waitingForPermission && reducer.records[parentIdentity]?.stateChangedAt == sessionTime(1), "Changing wait reason is not deduplicated")
}

func testSessionStopWithBackgroundTasksIsNotFinal() throws {
    for fields in [#""background_tasks":[{"status":"running"}]"#, #""background_tasks":[{"status":"paused"}]"#, #""session_crons":[{"paused":true}]"#, #""background_tasks":["opaque future entry"]"#] {
        var reducer = SessionReducer()
        reducer.apply(sessionEvent(.permissionRequest), at: sessionTime(0))
        let event = try decodeClaudeEvent("{\"session_id\":\"s1\",\"cwd\":\"/work\",\"hook_event_name\":\"Stop\",\(fields)}")
        reducer.apply(event, at: sessionTime(1))
        try expect(reducer.records[parentIdentity]?.state == .running && reducer.waitingRecords.isEmpty, "Active/paused/opaque background work cannot be falsely final")
    }
}

func testSessionStopWithEmptyArraysIsFinal() throws {
    var reducer = SessionReducer()
    reducer.apply(try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"Stop","background_tasks":[],"session_crons":[]}"#), at: sessionTime(0))
    try expect(reducer.records[parentIdentity]?.state == .waitingForReply, "Empty arrays permit final Stop")
}

func testSessionUnknownEventsAndNotificationsAreNoOps() throws {
    let ignored = [
        #"{"session_id":"s1","cwd":"/work","hook_event_name":"FutureEvent","message":"idle_prompt"}"#,
        #"{"session_id":"s1","cwd":"/work","hook_event_name":"Notification","notification_type":"auth_success"}"#,
        #"{"session_id":"s1","cwd":"/work","hook_event_name":"Notification","notification_type":"plugin_notification"}"#,
        #"{"session_id":"s1","cwd":"/work","hook_event_name":"Notification","message":"permission_prompt"}"#
    ]
    for json in ignored {
        let event = try decodeClaudeEvent(json)
        var reducer = SessionReducer()
        reducer.apply(event, at: sessionTime(0))
        try expect(reducer.records.isEmpty, "Ignored events do not manufacture sessions")
        reducer.apply(sessionEvent(.permissionRequest), at: sessionTime(1))
        let original = reducer.records
        reducer.apply(event, at: sessionTime(100))
        try expect(reducer.records == original, "Ignored events neither clear waits nor refresh retention")
    }
}

func testSessionChildStopCannotOverwriteParent() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.permissionRequest), at: sessionTime(0))
    reducer.apply(sessionEvent(.stop, agent: "a1"), at: sessionTime(1))
    reducer.apply(sessionEvent(.userPromptSubmit, agent: "a2"), at: sessionTime(2))
    try expect(reducer.records.count == 3, "Parent and each child have independent compound identities")
    try expect(reducer.records[parentIdentity]?.state == .waitingForPermission, "Child Stop does not touch parent wait")
    try expect(reducer.records[SessionIdentity(sessionID: "s1", agentID: "a1")]?.state == .waitingForReply, "Child wait remains visible independently")
    try expect(reducer.records[SessionIdentity(sessionID: "s1", agentID: "a2")]?.state == .running, "Sibling state independent")
}

func testSessionExplicitParentIdentityScopesChildren() throws {
    var reducer = SessionReducer()
    for parent in ["p1", "p2"] {
        reducer.apply(try decodeClaudeEvent("{\"session_id\":\"child-session\",\"cwd\":\"/work\",\"hook_event_name\":\"Stop\",\"parent_session_id\":\"\(parent)\",\"agent_id\":\"a1\",\"parent_agent_id\":\"outer\"}"), at: sessionTime(0))
    }
    try expect(reducer.records.count == 2, "Same agent ID under different parents cannot collide")
    let record = reducer.records[SessionIdentity(sessionID: "p1", agentID: "a1")]
    try expect(record?.sessionID == "child-session" && record?.parentSessionID == "p1" && record?.parentAgentID == "outer", "Preserve actual and parent identifiers without synthesizing bodies")
    try expect(Set(reducer.records.values.map(\.displayName)).count == 2, "Parent scope disambiguates otherwise identical child row names")
    try expect(SessionIdentity(sessionID: "a:b", agentID: "c") != SessionIdentity(sessionID: "a", agentID: "b:c"), "Structural compound keys cannot collide through concatenation")
}

func testSessionNotificationWithoutAgentDoesNotInventChild() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.notification, notification: .agentNeedsInput), at: sessionTime(0))
    try expect(reducer.records.count == 1 && reducer.records[parentIdentity]?.agentID == nil, "Missing agent identifier stays the known session identity")
}

func testSessionSameBasenamesRemainIndependentAndUnique() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.stop, id: "s1", cwd: "/one/project"), at: sessionTime(0))
    reducer.apply(sessionEvent(.stop, id: "s2", cwd: "/two/project"), at: sessionTime(0))
    reducer.apply(sessionEvent(.stop, id: "s1", cwd: "/one/project", agent: "a1"), at: sessionTime(0))
    let records = Array(reducer.records.values)
    try expect(Set(records.map(\.id)).count == 3 && Set(records.map(\.displayName)).count == 3, "Path basenames are never identity or ambiguous row names")
    try expect(records.allSatisfy { $0.displayName.contains($0.sessionID) && $0.displayName.contains("project") }, "Full session identifier disambiguates project label")
    try expect(reducer.records[SessionIdentity(sessionID: "s2")]?.cwd == "/two/project", "Store full cwd, not just basename")
}

func testSessionOrderingUsesPermissionThenNewestTransition() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.permissionRequest, id: "old-permission"), at: sessionTime(0))
    reducer.apply(sessionEvent(.permissionRequest, id: "new-permission"), at: sessionTime(2))
    reducer.apply(sessionEvent(.stop, id: "old-reply"), at: sessionTime(3))
    reducer.apply(sessionEvent(.stop, id: "new-reply"), at: sessionTime(4))
    reducer.apply(sessionEvent(.stop, id: "old-reply"), at: sessionTime(100))
    reducer.apply(sessionEvent(.sessionStart, id: "running"), at: sessionTime(101))
    try expect(reducer.waitingRecords.map(\.sessionID) == ["new-permission", "old-permission", "new-reply", "old-reply"], "Permission first, newest transition within reason; duplicate activity never reorders waits")
}

func testSessionOrderingHasDeterministicTieBreak() throws {
    let events = [sessionEvent(.stop, id: "b"), sessionEvent(.stop, id: "a", agent: "z"), sessionEvent(.stop, id: "a")]
    var first = SessionReducer(), second = SessionReducer()
    for event in events { first.apply(event, at: sessionTime(0)) }
    for event in events.reversed() { second.apply(event, at: sessionTime(0)) }
    try expect(first.waitingRecords.map(\.id) == second.waitingRecords.map(\.id), "Dictionary/insertion order cannot affect tied rows")
    try expect(first.waitingRecords.map(\.id) == [SessionIdentity(sessionID: "a"), SessionIdentity(sessionID: "a", agentID: "z"), SessionIdentity(sessionID: "b")], "Stable structural identity ordering")
}

func testSessionOlderEventsCannotRewindStateOrMetadata() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.permissionRequest), at: sessionTime(0))
    let original = reducer.records
    reducer.apply(sessionEvent(.postToolUse, cwd: "/stale"), at: sessionTime(-0.001))
    reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(-1))
    try expect(reducer.records == original, "Older events cannot regress lifecycle, wait or cwd even at epoch zero")
    reducer.apply(sessionEvent(.postToolUse), at: sessionTime(0))
    try expect(reducer.records[parentIdentity]?.state == .running, "Equal timestamps preserve received order, not silently lose a resume")
}

func testSessionActivityTimestampIsIndependentOfTransition() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.sessionStart), at: sessionTime(-1))
    reducer.apply(sessionEvent(.postToolUse), at: sessionTime(0))
    try expect(reducer.records[parentIdentity]?.stateChangedAt == sessionTime(-1) && reducer.records[parentIdentity]?.lastActivityAt == sessionTime(0), "Epoch zero is a valid activity timestamp, not an unset sentinel")
}

func testSessionEndMarksLifecycleAndHidesWaitWithoutInventingUIState() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.permissionRequest), at: sessionTime(0))
    reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(1))
    let record = reducer.records[parentIdentity]
    try expect(record?.liveness == .ended && record?.livenessChangedAt == sessionTime(1), "Explicit end supplies retention lifecycle timestamp")
    try expect(record?.lastActivityAt == sessionTime(1) && reducer.waitingRecords.isEmpty, "Ended sessions retained but hidden from actionable list")
    try expect(record?.state == .waitingForPermission && record?.stateChangedAt == sessionTime(0), "Lifecycle is separate from the three approved UI states")
    reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(2))
    try expect(reducer.records[parentIdentity]?.livenessChangedAt == sessionTime(1), "Repeated end does not postpone ended retention origin")
}

func testSessionEndWithoutPriorStateIsHidden() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(0))
    try expect(reducer.records[parentIdentity]?.liveness == .ended && reducer.waitingRecords.isEmpty, "An end-only session is retained without becoming an actionable wait")
}

func testSessionNewerActivityReopensEndedAsUnknownNotAlive() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(0))
    reducer.apply(sessionEvent(.userPromptSubmit), at: sessionTime(1))
    try expect(reducer.records[parentIdentity]?.liveness == .unknown && reducer.records[parentIdentity]?.livenessChangedAt == nil, "New activity supersedes end but cannot prove PID liveness")
    reducer.apply(sessionEvent(.stop), at: sessionTime(2))
    try expect(reducer.waitingRecords.count == 1, "A resumed session can wait again")
}

func testSessionOptionalPIDNeverImpliesDeadOrAlive() throws {
    for metadata in ["", #", "pid":123, "host":"vscode", "tty":"/dev/ttys012""#] {
        var reducer = SessionReducer()
        reducer.apply(try decodeClaudeEvent("{\"session_id\":\"s1\",\"cwd\":\"/work\",\"hook_event_name\":\"Stop\"\(metadata)}"), at: sessionTime(0))
        try expect(reducer.records[parentIdentity]?.liveness == .unknown, "Payload PID is a hint, not a local liveness probe")
        reducer.apply(sessionEvent(.stop), at: sessionTime(1))
        if !metadata.isEmpty {
            try expect(reducer.records[parentIdentity]?.processID == 123 && reducer.records[parentIdentity]?.host == .visualStudioCode, "Missing later optional hints do not erase known metadata")
        }
    }
}

func testSessionRecordsRoundTripForNextTask() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.stop, agent: "a1"), at: sessionTime(0))
    let original = Array(reducer.records.values)
    let decoded = try JSONDecoder().decode([SessionRecord].self, from: JSONEncoder().encode(original))
    try expect(decoded == original, "Public Codable/Equatable records are storage-ready without raw payloads")
    let restored = SessionReducer(records: Dictionary(uniqueKeysWithValues: decoded.map { ($0.id, $0) }))
    try expect(restored.records == reducer.records && restored.waitingRecords == reducer.waitingRecords, "Reducer can be initialized from persisted records")
    var record = decoded[0]
    record.liveness = .confirmedDead
    record.livenessChangedAt = sessionTime(1)
    let dead = SessionReducer(records: [record.id: record])
    try expect(dead.waitingRecords.isEmpty && record.lastActivityAt == sessionTime(0), "Task 8 can record confirmed death independently of last activity")
    record.liveness = .alive
    try expect(SessionReducer(records: [record.id: record]).waitingRecords.count == 1, "An explicitly live record remains actionable")
}

func testSessionParentEndEndsKnownChildrenWithoutInventingActivity() throws {
    for hasRoot in [false, true] {
        var reducer = SessionReducer()
        if hasRoot {
            reducer.apply(sessionEvent(.stop), at: sessionTime(0))
        }
        reducer.apply(sessionEvent(.permissionRequest, agent: "a1"), at: sessionTime(1))
        reducer.apply(ClaudeEvent(sessionID: "child-session", cwd: "/work/child", kind: .stop,
                                  agentID: "a2", parentSessionID: "s1"), at: sessionTime(2))
        reducer.apply(sessionEvent(.sessionStart, agent: "a3"), at: sessionTime(3))
        reducer.apply(sessionEvent(.permissionRequest, id: "other", agent: "a1"), at: sessionTime(4))
        let children = reducer.records.values.filter { $0.id.sessionID == "s1" && $0.id.agentID != nil }
        let otherIdentity = SessionIdentity(sessionID: "other", agentID: "a1")
        let other = reducer.records[otherIdentity]

        reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(5))

        try expect(reducer.records[parentIdentity]?.liveness == .ended, "Parent end retains the root lifecycle even without a prior root")
        for original in children {
            var expected = original
            expected.liveness = .ended
            expected.livenessChangedAt = sessionTime(5)
            try expect(reducer.records[original.id] == expected, "Parent end only changes child liveness, not activity, state, transition time or metadata")
        }
        try expect(reducer.waitingRecords.map(\.id) == [otherIdentity], "All known children are hidden while unrelated waits remain actionable")
        try expect(reducer.records[otherIdentity] == other, "Parent end cannot affect another session's child")
        reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(6))
        try expect(children.allSatisfy { reducer.records[$0.id]?.livenessChangedAt == sessionTime(5) }, "Repeated parent end preserves each child's retention origin")
    }
}

func testSessionParentEndDoesNotRewindNewerChildActivity() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.stop), at: sessionTime(0))
    reducer.apply(sessionEvent(.permissionRequest, agent: "older"), at: sessionTime(1))
    reducer.apply(sessionEvent(.permissionRequest, agent: "equal"), at: sessionTime(5))
    reducer.apply(sessionEvent(.permissionRequest, agent: "newer"), at: sessionTime(10))
    let newerIdentity = SessionIdentity(sessionID: "s1", agentID: "newer")
    let newer = reducer.records[newerIdentity]

    reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(5))

    try expect(reducer.records[newerIdentity] == newer, "Parent end cannot rewind a child's newer activity or lifecycle")
    for agent in ["older", "equal"] {
        try expect(reducer.records[SessionIdentity(sessionID: "s1", agentID: agent)]?.liveness == .ended, "Parent end applies to children at or before its timestamp")
    }
    try expect(reducer.waitingRecords.map(\.id) == [newerIdentity], "Only the child with newer activity remains actionable")
}

func testSessionStaleParentEndDoesNotEndChildren() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.permissionRequest, agent: "a1"), at: sessionTime(1))
    reducer.apply(sessionEvent(.stop), at: sessionTime(10))
    let original = reducer.records

    reducer.apply(sessionEvent(.sessionEnd), at: sessionTime(5))

    try expect(reducer.records == original, "Root timestamp guard rejects stale end before changing any child")
}

func testSessionChildEndDoesNotEndParent() throws {
    var reducer = SessionReducer()
    reducer.apply(sessionEvent(.stop), at: sessionTime(0))
    reducer.apply(sessionEvent(.permissionRequest, agent: "a1"), at: sessionTime(1))
    reducer.apply(sessionEvent(.permissionRequest, agent: "a2"), at: sessionTime(2))
    let childIdentity = SessionIdentity(sessionID: "s1", agentID: "a1")
    let siblingIdentity = SessionIdentity(sessionID: "s1", agentID: "a2")
    let parent = reducer.records[parentIdentity]
    let sibling = reducer.records[siblingIdentity]

    reducer.apply(sessionEvent(.sessionEnd, agent: "a1"), at: sessionTime(3))

    try expect(reducer.records[childIdentity]?.liveness == .ended, "Child end marks its own lifecycle")
    try expect(reducer.records[parentIdentity] == parent && reducer.records[siblingIdentity] == sibling, "Child end does not mutate parent or sibling")
    try expect(Set(reducer.waitingRecords.map(\.id)) == [parentIdentity, siblingIdentity], "Child end only hides that child's wait")
}
