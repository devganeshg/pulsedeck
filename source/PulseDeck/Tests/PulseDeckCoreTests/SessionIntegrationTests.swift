import Foundation
import PulseDeckCore

func integrationRecord(_ id: String = "session-1", cwd: String = "/one/project", agent: String? = nil,
                       parent: String? = nil, state: SessionState = .waitingForReply, at: Double = 100) -> SessionRecord {
    SessionRecord(event: ClaudeEvent(sessionID: id, cwd: cwd, kind: .stop, agentID: agent, parentSessionID: parent),
                  state: state, at: Date(timeIntervalSince1970: at))
}

func testNavigationResumeValidationAndQuoting() throws {
    let record = integrationRecord(cwd: "/work/it's;$()unicode")
    let command = try NavigationPlan.resumeCommand(for: record)
    try expect(command == "cd -- '/work/it'\\''s;$()unicode' && 'claude' '--resume' 'session-1'", "Every shell argument is single-quoted")
    for id in ["", "-x", "a;evil", "a\nb", "a\n", "a\r\n", String(repeating: "a", count: 257), "unicode.invalid"] {
        do { _ = try NavigationPlan.resumeCommand(for: integrationRecord(id)); throw TestFailure(description: "unsafe ID accepted") }
        catch is NavigationPlan.Failure { }
    }
    for cwd in ["relative", "/work\nnext", "/nul\0x", "/tab\tx"] {
        do { _ = try NavigationPlan.resumeCommand(for: integrationRecord(cwd: cwd)); throw TestFailure(description: "unsafe cwd accepted") }
        catch is NavigationPlan.Failure { }
    }
    let child = integrationRecord("unresumable-agent", agent: "a1", parent: "parent-uuid")
    let childCommand = try NavigationPlan.resumeCommand(for: child)
    try expect(childCommand.contains("'parent-uuid'"), "Resume uses root parent scope, not agent session")
    let escaped = NavigationPlan.appleScriptString("a\\b\"c\nd\r")
    try expect(escaped == "\"a\\\\b\\\"c\\nd\\r\"", "AppleScript string escapes metacharacters")
}

func testNavigationWorkspaceRequiresUniqueExactEvidence() throws {
    let record = integrationRecord()
    let exact = NavigationPlan.WindowEvidence(id: 1, document: "/one/project", title: "project — Visual Studio Code")
    let other = NavigationPlan.WindowEvidence(id: 2, document: "/two/project", title: "project — Visual Studio Code")
    try expect(NavigationPlan.workspaceWindow(for: record, windows: [exact, other]) == 1, "Exact document path disambiguates basename")
    try expect(NavigationPlan.workspaceWindow(for: record, windows: [exact, exact]) == nil, "Multiple exact candidates are ambiguous")
    let titleOnly = NavigationPlan.WindowEvidence(id: 3, document: nil, title: "project — Visual Studio Code")
    try expect(NavigationPlan.workspaceWindow(for: record, windows: [titleOnly]) == nil, "Title substring alone is never exact proof")
    try expect(NavigationPlan.workspaceWindow(for: record, windows: [.init(id: 4, document: "/one/project/file.swift", title: "project")]) == nil, "File inside a directory does not prove workspace root")
}

func testNotificationDeduperTransitionsPersistenceAndBounds() throws {
    let record = integrationRecord()
    var deduper = NotificationDeduper()
    let key = NotificationDeduper.Key(record)
    try expect(deduper.shouldDeliver(record), "First wait is eligible")
    deduper.recordDelivered(key)
    try expect(!deduper.shouldDeliver(record), "Same wait is suppressed")
    let restored = try JSONDecoder().decode(NotificationDeduper.self, from: JSONEncoder().encode(deduper))
    try expect(!restored.shouldDeliver(record), "Restart consults persisted delivery")
    try expect(restored.shouldDeliver(integrationRecord(at: 101)), "New transition after running is eligible")
    try expect(restored.shouldDeliver(integrationRecord(agent: "a1")), "Compound child identity independent")
    try expect(!restored.shouldDeliver(integrationRecord(state: .running)), "Running not notified")
    for n in 0..<600 { deduper.recordDelivered(.init(integrationRecord("s-\(n)", at: Double(n)))) }
    deduper.prune(active: [record], at: Date(timeIntervalSince1970: 1000))
    try expect(deduper.keys.count <= 512, "Delivery ledger is bounded")
    try expect(deduper.keys.allSatisfy { $0.identity == record.id }, "Inactive identities pruned")
}

func testSessionPresentationCompoundLabelsAndWaitingOnly() throws {
    var a = integrationRecord("abcdef1111")
    let b = integrationRecord("abcdef2222", cwd: "/two/project")
    let child = integrationRecord("child", agent: "agent", parent: "abcdef1111")
    a.host = .visualStudioCode
    let rows = SessionPresentation.waiting([a, b, child, integrationRecord("running", state: .running)])
    try expect(rows.count == 3 && Set(rows.map(\.id)).count == 3, "Actionable list preserves compound identity")
    try expect(SessionPresentation.label(a, among: rows) != SessionPresentation.label(b, among: rows), "Duplicate basename labels distinguish records")
    try expect(SessionPresentation.label(child, among: rows).contains("child"), "Child marker visible")
    try expect(SessionPresentation.context(a) == "VS Code · Waiting for reply", "Known host is presented with the actionable reason")
    try expect(SessionPresentation.context(b) == "Waiting for reply", "Unknown host is not invented")
    try expect(SessionPresentation.tooltip(a).contains(a.cwd) && SessionPresentation.tooltip(a).contains("abcdef11"), "Tooltip includes full cwd and short ID")
}
