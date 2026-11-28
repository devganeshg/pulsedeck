import Foundation

public enum SessionPresentation {
    public static func waiting(_ records: [SessionRecord]) -> [SessionRecord] {
        SessionReducer(records: Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })).waitingRecords
    }
    public static func project(_ record: SessionRecord) -> String {
        let name = URL(fileURLWithPath: record.cwd).lastPathComponent
        return name.isEmpty ? "/" : name
    }
    public static func reason(_ record: SessionRecord) -> String {
        record.state == .waitingForPermission ? "Permission required" : "Waiting for reply"
    }
    public static func context(_ record: SessionRecord) -> String {
        let host: String?
        switch record.host {
        case .visualStudioCode: host = "VS Code"
        case .terminal: host = "Terminal"
        case .iTerm2: host = "iTerm2"
        case nil: host = nil
        }
        return [host, reason(record)].compactMap { $0 }.joined(separator: " · ")
    }
    public static func label(_ record: SessionRecord, among records: [SessionRecord]) -> String {
        let short = String(record.id.sessionID.prefix(8))
        let collisions = records.filter { $0.id != record.id && String($0.id.sessionID.prefix(8)) == short }
        let scope = collisions.contains { $0.id.sessionID != record.id.sessionID } ? record.id.sessionID : short
        return project(record) + " · " + scope + (record.id.agentID.map { " · child \($0)" } ?? "")
    }
    public static func tooltip(_ record: SessionRecord) -> String {
        record.cwd + "\nSession " + record.id.sessionID + (record.id.agentID.map { "\nChild \($0)" } ?? "")
    }
}
