import Foundation

/// Conservative public-API navigation: only an exact root document proves a workspace match.
public enum NavigationPlan {
    public enum Failure: Error { case invalidSessionID, invalidDirectory }
    public struct WindowEvidence {
        public let id: Int
        public let document: String?
        public let title: String?
        public init(id: Int, document: String?, title: String?) {
            self.id = id; self.document = document; self.title = title
        }
    }

    public static func workspaceWindow(for record: SessionRecord, windows: [WindowEvidence]) -> Int? {
        guard validDirectory(record.cwd) else { return nil }
        let root = URL(fileURLWithPath: record.cwd).standardizedFileURL.path
        let matches = windows.filter { window in
            guard let document = window.document else { return false }
            let path: String
            if document.hasPrefix("file:") {
                guard let url = URL(string: document), url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return false }
                path = url.path
            } else { path = document }
            return validDirectory(path) && URL(fileURLWithPath: path).standardizedFileURL.path == root
        }
        return matches.count == 1 ? matches.first?.id : nil
    }

    public static func resumeCommand(for record: SessionRecord) throws -> String {
        let id = record.id.sessionID // Parent scope for children, never an agent ID.
        guard id.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,255}$", options: .regularExpression) != nil else { throw Failure.invalidSessionID }
        guard validDirectory(record.cwd) else { throw Failure.invalidDirectory }
        return "cd -- \(quote(record.cwd)) && \(quote("claude")) \(quote("--resume")) \(quote(id))"
    }

    public static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r") + "\""
    }
    private static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private static func validDirectory(_ value: String) -> Bool {
        value.hasPrefix("/") && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}
