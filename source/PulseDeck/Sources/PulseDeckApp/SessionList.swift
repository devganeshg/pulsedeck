import SwiftUI
import PulseDeckCore

struct SessionList: View {
    let sessions: [SessionRecord]
    let loaded: Bool
    let error: String?
    let notice: String?
    let onSelect: (SessionRecord) -> Void
    let onRecover: (SessionRecord) -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("AI sessions").fontWeight(.medium)
                Spacer()
                if error == nil && loaded && !sessions.isEmpty {
                    Button("Clear all") { onClear() }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Remove these waiting records. A session reappears only when it waits again.")
                }
                Text(error == nil && loaded ? "\(sessions.count)" : "—").monospacedDigit().foregroundStyle(.secondary)
            }.font(.system(size: 11))
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if !loaded {
                Text("Loading AI sessions…").font(.system(size: 11)).foregroundStyle(.secondary)
            } else if sessions.isEmpty {
                Text("No sessions need attention").font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            } else if sessions.count > 5 {
                ScrollView { rows }.frame(height: 5 * 36)
            } else { rows }
            if let notice {
                Text(notice).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(sessions) { session in
                Button { onSelect(session) } label: {
                    HStack(spacing: 7) {
                        Circle().fill(session.state == .waitingForPermission ? Color.red : Color.yellow).frame(width: 5, height: 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(SessionPresentation.label(session, among: sessions)).lineLimit(1)
                            Text(SessionPresentation.context(session)).font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(session.stateChangedAt, style: .relative).font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11)).frame(height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Session recovery…") { onRecover(session) }
                }
                .help(SessionPresentation.tooltip(session))
                .accessibilityLabel("\(SessionPresentation.label(session, among: sessions)), \(SessionPresentation.reason(session))")
            }
        }
    }
}
