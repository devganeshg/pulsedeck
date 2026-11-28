import Foundation
import PulseDeckCore

func decodeClaudeEvent(_ json: String) throws -> ClaudeEvent {
    try JSONDecoder().decode(ClaudeEvent.self, from: Data(json.utf8))
}

func testClaudeEventMinimalPayload() throws {
    let event = try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work/project","hook_event_name":"Stop"}"#)
    try expect(event.sessionID == "s1" && event.cwd == "/work/project" && event.kind == .stop, "Decode installed-version minimal payload")
    try expect(event.agentID == nil && event.parentSessionID == nil && event.parentAgentID == nil, "Missing child metadata stays absent")
    try expect(event.processID == nil && event.host == nil && event.tty == nil, "Older payloads need no host lifecycle metadata")
    try expect(event.backgroundTaskCount == nil && event.sessionCronCount == nil && !event.hasActiveBackgroundWork, "Absent newer arrays preserve final Stop")
}

func testClaudeEventRejectsMalformedRequiredFields() throws {
    let invalid = [
        "not JSON", "[]", "{}",
        #"{"cwd":"/work","hook_event_name":"Stop"}"#,
        #"{"session_id":"s1","hook_event_name":"Stop"}"#,
        #"{"session_id":"s1","cwd":"/work"}"#,
        #"{"session_id":null,"cwd":"/work","hook_event_name":"Stop"}"#,
        #"{"session_id":12,"cwd":"/work","hook_event_name":"Stop"}"#,
        #"{"session_id":"","cwd":"/work","hook_event_name":"Stop"}"#,
        #"{"session_id":"s1","cwd":"   ","hook_event_name":"Stop"}"#,
        #"{"session_id":"s1","cwd":"/work","hook_event_name":""}"#
    ]
    for json in invalid {
        do {
            _ = try decodeClaudeEvent(json)
        } catch { continue }
        throw TestFailure(description: "Malformed required payload must throw")
    }
}

func testClaudeEventMapsKnownKindsAndIgnoresUnknownKind() throws {
    let kinds: [(String, ClaudeEvent.Kind)] = [
        ("UserPromptSubmit", .userPromptSubmit), ("SessionStart", .sessionStart),
        ("PostToolUse", .postToolUse), ("PostToolUseFailure", .postToolUseFailure),
        ("PermissionRequest", .permissionRequest), ("Notification", .notification),
        ("Stop", .stop), ("SessionEnd", .sessionEnd), ("FutureEvent", .unknown)
    ]
    for (name, kind) in kinds {
        let event = try decodeClaudeEvent("{\"session_id\":\"s1\",\"cwd\":\"/work\",\"hook_event_name\":\"\(name)\"}")
        try expect(event.kind == kind, "Known event mapping or explicit unknown, not malformed")
    }
}

func testClaudeEventClassifiesOnlyNotificationType() throws {
    let cases: [(String, ClaudeEvent.NotificationType)] = [
        ("permission_prompt", .permissionPrompt), ("idle_prompt", .idlePrompt),
        ("agent_needs_input", .agentNeedsInput), ("input_elicitation", .inputElicitation),
        ("elicitation_dialog", .inputElicitation),
        ("auth_success", .unknown), ("plugin_update", .unknown)
    ]
    for (raw, expected) in cases {
        let event = try decodeClaudeEvent("{\"session_id\":\"s1\",\"cwd\":\"/work\",\"hook_event_name\":\"Notification\",\"notification_type\":\"\(raw)\",\"message\":\"permission_prompt idle_prompt SECRET\"}")
        try expect(event.notificationType == expected, "Classification uses only the typed notification discriminator")
    }
    let noType = try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"Notification","message":"Claude needs your permission"}"#)
    try expect(noType.notificationType == nil, "Never infer classification from human message text")
}

func testClaudeEventOptionalIdentityAndLifecycle() throws {
    let event = try decodeClaudeEvent(#"{"session_id":"child-session","cwd":"/work","hook_event_name":"Stop","agent_id":"a1","parent_session_id":"parent","parent_agent_id":"outer","pid":123,"host":"vscode","tty":"/dev/ttys012","future":{"token":"SECRET"}}"#)
    try expect(event.identity == SessionIdentity(sessionID: "parent", agentID: "a1"), "Child identity is scoped to the parent session")
    try expect(event.parentSessionID == "parent" && event.parentAgentID == "outer", "Optional parent identifiers survive")
    try expect(event.processID == 123 && event.host == .visualStudioCode && event.tty == "/dev/ttys012", "Explicit lifecycle/navigation hints remain optional")
    let empty = try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"Stop","agent_id":"","parent_session_id":null,"pid":0,"host":"arbitrary SECRET","tty":null}"#)
    try expect(empty.agentID == nil && empty.processID == nil && empty.host == nil && empty.tty == nil, "No invented identity or trusted arbitrary host string")
}

func testClaudeEventCountsOpaqueBackgroundArrays() throws {
    let event = try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"Stop","background_tasks":[{"status":"running","prompt":"SECRET"},{"status":"paused"}],"session_crons":[{"expression":"* * * * *","message":"SECRET"}]}"#)
    try expect(event.backgroundTaskCount == 2 && event.sessionCronCount == 1 && event.hasActiveBackgroundWork, "Count opaque elements without retaining their bodies")
    let empty = try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"Stop","background_tasks":[],"session_crons":[]}"#)
    try expect(empty.backgroundTaskCount == 0 && empty.sessionCronCount == 0 && !empty.hasActiveBackgroundWork, "Explicit empty arrays mean no active work")
    let null = try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"Stop","background_tasks":null,"session_crons":null}"#)
    try expect(!null.hasActiveBackgroundWork, "Null optional arrays behave like older missing fields")
}

func testClaudeEventRejectsMalformedKnownOptionalFields() throws {
    let badFields = [#""agent_id":{}"#, #""notification_type":42"#, #""pid":"123""#, #""background_tasks":false"#, #""session_crons":1"#]
    for fields in badFields {
        do {
            _ = try decodeClaudeEvent("{\"session_id\":\"s1\",\"cwd\":\"/work\",\"hook_event_name\":\"Stop\",\(fields)}")
        } catch { continue }
        throw TestFailure(description: "Known malformed optional fields must not produce a false final Stop")
    }
}

func testClaudeEventDropsRawBodiesAndUnknownFields() throws {
    let event = try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"PermissionRequest","prompt":"SECRET_PROMPT","tool_input":{"command":"SECRET_COMMAND"},"transcript":"SECRET_TRANSCRIPT","transcript_path":"SECRET_PATH","message":"SECRET_MESSAGE","title":"SECRET_TITLE","tool_name":"SECRET_TOOL","future":{"auth_token":"SECRET_AUTH"}}"#)
    let clean = try decodeClaudeEvent(#"{"session_id":"s1","cwd":"/work","hook_event_name":"PermissionRequest"}"#)
    try expect(event == clean, "Raw/unknown input cannot survive in the minimal event model")
    try expect(!String(reflecting: event).contains("SECRET"), "No raw body even in model reflection")
    var reducer = SessionReducer()
    reducer.apply(event, at: Date(timeIntervalSince1970: 0))
    let stored = try JSONEncoder().encode(Array(reducer.records.values))
    let text = String(decoding: stored, as: UTF8.self)
    try expect(!text.contains("SECRET") && !text.contains("tool_input") && !text.contains("transcript"), "Codable records cannot persist discarded secrets")
}
