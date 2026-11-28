import AppKit
import SwiftUI
import PulseDeckCore

/// Explicit fallback panel. No command, permission prompt, or clipboard mutation on appearance.
struct NavigationRecoveryView: View {
    @ObservedObject var model: AppModel
    let record: SessionRecord
    private var command: String? { try? NavigationPlan.resumeCommand(for: record) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find or resume Claude").font(.headline)
            Text(SessionPresentation.tooltip(record)).font(.caption).textSelection(.enabled)
            Text(model.navigationNotice ?? "No exact session was selected.").fixedSize(horizontal: false, vertical: true)
            if model.navigationNeedsAccessibility {
                Text("Accessibility lets \(ProductIdentity.appName) inspect existing VS Code window document paths. It cannot select an integrated terminal or extension conversation. Grant opens the normal macOS permission flow; no bypass is attempted.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Grant Accessibility…", action: model.grantAccessibility)
            }
            Button("Try workspace focus again") { model.retryNavigation(record) }
            HStack {
                Button("Copy project path") { copy(record.cwd) }
                Button("Copy session ID") { copy(record.id.sessionID) }
            }
            HStack {
                Button("Copy resume command") { if let command { copy(command) } }.disabled(command == nil)
                Button("Resume in Terminal…") { model.resumeInTerminal(record) }.disabled(command == nil)
            }
            Text("Resume explicitly sends the quoted command to Terminal and may show macOS Automation permission. It does not mark the session replied or clear its wait. Child sessions resume their parent session scope.")
                .font(.caption).foregroundStyle(.secondary)
            if command == nil { Text("Resume is unavailable: invalid session ID or project path.").font(.caption).foregroundStyle(.red) }
            if let copyNotice = model.navigationCopyNotice { Text(copyNotice).font(.caption).foregroundStyle(.secondary) }
        }.padding(20).frame(width: 520)
    }
    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        model.navigationCopyNotice = NSPasteboard.general.setString(value, forType: .string) ? "Copied." : "Clipboard write failed."
    }
}
