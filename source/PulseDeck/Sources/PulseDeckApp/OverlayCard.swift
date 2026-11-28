import SwiftUI
import PulseDeckCore
import PulseDeckMac

struct OverlayCard: View {
    @ObservedObject var model: AppModel
    let onSettings: () -> Void
    let onSession: (SessionRecord) -> Void

    var body: some View {
        Group {
            if model.preferences.compact { capsule } else { card }
        }
        .foregroundStyle(.white.opacity(0.9))
        .background(.ultraThinMaterial)
        .background(model.preferences.compact
            ? Color(red: 0.09, green: 0.075, blue: 0.13).opacity(0.96)
            : Color(red: 0.055, green: 0.06, blue: 0.065).opacity(0.94))
        .clipShape(RoundedRectangle(cornerRadius: model.preferences.compact ? 18 : 8))
        .overlay {
            RoundedRectangle(cornerRadius: model.preferences.compact ? 18 : 8)
                .strokeBorder(model.preferences.compact ? .white.opacity(0.18) : .white.opacity(0.12), lineWidth: 0.5)
        }
        .environment(\.colorScheme, .dark)
        .fixedSize(horizontal: true, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: OverlaySizeKey.self, value: proxy.size)
        })
        .onPreferenceChange(OverlaySizeKey.self) { size in
            DispatchQueue.main.async {
                model.overlay.fitContent(size)
            }
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(.white.opacity(0.05))
            VStack(spacing: 17) {
                MetricRow(title: "CPU", metrics: model.snapshot.cpu, isCPU: true)
                MetricRow(title: "GPU", metrics: model.snapshot.gpu)
                MemoryRow(memory: model.snapshot.memory)
            }
            .padding(16)
            Divider().overlay(.white.opacity(0.05))
            SessionList(sessions: model.waitingSessions, loaded: model.sessionsLoaded,
                        error: model.sessionStoreError, notice: model.navigationNotice,
                        onSelect: onSession, onRecover: model.showRecovery, onClear: model.clearAllWaiting).padding(16)
        }
        .frame(width: 320)
    }

    private var header: some View {
        HStack(spacing: 10) {
            OverlayTitleHandle().fixedSize().frame(height: 24)
            Spacer(minLength: 0)
            modeButton
            Button(action: onSettings) { Image(systemName: "gearshape") }
                .buttonStyle(.plain).help("Settings").accessibilityLabel("Open settings")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private var modeButton: some View {
        Button { model.overlay.toggleClickThrough() } label: {
            Image(systemName: model.preferences.clickThrough ? "cursorarrow.slash" : "cursorarrow")
        }
        .buttonStyle(.plain)
        .help("Toggle click-through. Recover with the \(ProductIdentity.appName) menu-bar item.")
        .accessibilityLabel("Toggle click-through")
    }

    private var capsule: some View {
        HStack(spacing: 7) {
            OverlayTitleHandle().fixedSize().frame(height: 24)
            compactProcessor("CPU", model.snapshot.cpu)
            compactProcessor("GPU", model.snapshot.gpu)
            Button { onSettings() } label: {
                Text("C \(model.claudeRunningCount.map(String.init) ?? "—")")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background((model.waitingCount == "0" ? Color.gray : Color.orange).opacity(0.22), in: Capsule())
                    .foregroundStyle(model.waitingCount == "0" ? Color.secondary : Color.orange)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Claude Code running processes: \(model.claudeRunningCount.map(String.init) ?? "unavailable")")
            .help("Running Claude Code processes: \(model.claudeRunningCount.map(String.init) ?? "unavailable"). Waiting for input: \(model.waitingCount). Hooks: \(model.hookStatus.rawValue). Click to open integration settings.")
            modeButton
            Text(statusLabel)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .frame(width: 22, height: 22)
                .background(statusColor, in: Circle())
                .help(statusHelp)
                .accessibilityLabel(statusHelp)
        }
        .font(.system(size: 10)).monospacedDigit()
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(width: 300, height: 38)
        .simultaneousGesture(DragGesture(minimumDistance: 4)
            .onChanged { model.overlay.updateDrag(translation: $0.translation) }
            .onEnded { _ in model.overlay.endDrag() })
    }

    private func compactProcessor(_ title: String, _ metrics: ProcessorMetrics) -> some View {
        HStack(spacing: 2) {
            Text(title).fontWeight(.semibold).foregroundStyle(.secondary)
            Text(metrics.usage.value.map { String(format: "%.0f%%", $0) } ?? "—")
                .foregroundStyle(usageColor(metrics.usage.value)).help(metricHelp(metrics.usage))
        }
        .fixedSize()
    }

    private var highestUtilization: Double? {
        [model.snapshot.cpu.usage.value, model.snapshot.gpu.usage.value]
            .compactMap { $0 }.max()
    }

    private var statusLabel: String {
        guard let highestUtilization else { return "?" }
        switch UtilizationLevel(percent: highestUtilization) {
        case .normal: return "S"
        case .warning: return "W"
        case .critical: return "H"
        }
    }

    private var statusColor: Color { usageColor(highestUtilization) }

    private var statusHelp: String {
        guard let highestUtilization else { return "Live processor status unavailable" }
        switch UtilizationLevel(percent: highestUtilization) {
        case .normal: return "Stable processor load"
        case .warning: return "Warm processor load"
        case .critical: return "High processor load"
        }
    }
}

private struct OverlaySizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}
