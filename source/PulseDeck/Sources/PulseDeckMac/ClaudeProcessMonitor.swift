import Foundation
import CPulseDeckSensors

public enum ClaudeProcessMonitor {
    public static func currentCount() -> Int? {
        let count = fm_claude_process_count()
        return count >= 0 ? Int(count) : nil
    }

    public static func isClaudeProcess(name: String?) -> Bool {
        name == "claude"
    }
}
