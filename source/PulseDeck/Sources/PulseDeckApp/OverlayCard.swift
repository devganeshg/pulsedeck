import SwiftUI
import CoreGraphics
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
            compactProcessor("CPU", model.snapshot.cpu).frame(width: 50, alignment: .leading)
            compactProcessor("GPU", model.snapshot.gpu).frame(width: 50, alignment: .leading)
            Button { onSettings() } label: {
                Text("C \(model.claudeRunningCount.map(String.init) ?? "—")")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background((model.waitingCount == "0" ? Color.gray : Color.orange).opacity(0.22), in: Capsule())
                    .foregroundStyle(model.waitingCount == "0" ? Color.secondary : Color.orange)
            }
            .buttonStyle(.plain)
            .frame(width: 34)
            .accessibilityLabel("Claude Code running processes: \(model.claudeRunningCount.map(String.init) ?? "unavailable")")
            .help("Running Claude Code processes: \(model.claudeRunningCount.map(String.init) ?? "unavailable"). Waiting for input: \(model.waitingCount). Hooks: \(model.hookStatus.rawValue). Click to open integration settings.")
            modeButton.frame(width: 18)
            Text(statusLabel)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .frame(width: 22, height: 22)
                .background(statusColor, in: Circle())
                .help(statusHelp)
                .accessibilityLabel(statusHelp)
        }
        .font(.system(size: 10)).monospacedDigit()
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(height: 38)
        .background {
            if model.preferences.companionPet != .hidden {
                GeometryReader { geometry in
                    CapsuleCompanion(pet: model.preferences.companionPet, travelWidth: geometry.size.width)
                }
                .opacity(0.3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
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

private struct CapsuleCompanion: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pet: CompanionPet
    let travelWidth: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion ? 5 : 1)) { context in
            let idle = [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
                .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
                .min() ?? 0
            let resting = idle >= 90
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 48)
            let walking = !resting && !reduceMotion && (phase < 20 || (phase >= 24 && phase < 44))
            let alternate = walking && Int(phase) % 2 == 0
            let progress = resting || reduceMotion ? 1 :
                (phase < 20 ? phase / 20 : (phase < 24 ? 1 : (phase < 44 ? 1 - (phase - 24) / 20 : 0)))
            let position = 12 + max(0, travelWidth - 56) * progress
            CompanionArtwork(pet: pet, resting: resting, alternate: alternate,
                             blinking: !reduceMotion && !walking && Int(phase) % 4 == 2)
                .frame(width: 32, height: 24)
                .scaleEffect(x: phase < 24 || resting || reduceMotion ? 1 : -1, y: 1)
                .offset(x: position, y: 7)
                .animation(resting || reduceMotion ? nil : .linear(duration: 1), value: position)
                .frame(width: travelWidth, height: 38, alignment: .topLeading)
                .help("\(pet.label): \(resting ? "resting" : "active")")
                .accessibilityLabel("\(pet.label) companion, \(resting ? "resting" : "active")")
        }
        .frame(width: travelWidth, height: 38)
    }

}

struct CompanionArtwork: View {
    let pet: CompanionPet
    var resting = false
    var alternate = false
    var blinking = false

    var body: some View {
        Canvas { canvas, size in
            let scale = min(size.width / 32, size.height / 24)
            canvas.translateBy(x: (size.width - 32 * scale) / 2, y: (size.height - 24 * scale) / 2)
            canvas.scaleBy(x: scale, y: scale)
            let fur: Color = pet == .cat ? Color(red: 0.98, green: 0.62, blue: 0.28) :
                (pet == .dog ? Color(red: 0.75, green: 0.53, blue: 0.36) : Color(red: 0.75, green: 0.79, blue: 0.87))
            let detail = Color(red: 0.24, green: 0.18, blue: 0.22)
            func ellipse(_ rect: CGRect, _ color: Color) { canvas.fill(Path(ellipseIn: rect), with: .color(color)) }
            func triangle(_ first: CGPoint, _ second: CGPoint, _ third: CGPoint, _ color: Color) {
                var path = Path()
                path.move(to: first); path.addLine(to: second); path.addLine(to: third); path.closeSubpath()
                canvas.fill(path, with: .color(color))
            }
            guard pet != .hidden else { return }
            if resting {
                ellipse(CGRect(x: 4, y: 12, width: 23, height: 10), fur)
                ellipse(CGRect(x: 18, y: 12, width: 11, height: 9), fur)
                ellipse(CGRect(x: 7, y: 15, width: 13, height: 5), .white.opacity(0.35))
                var eye = Path()
                eye.move(to: CGPoint(x: 22, y: 16))
                eye.addQuadCurve(to: CGPoint(x: 26, y: 16), control: CGPoint(x: 24, y: 18))
                canvas.stroke(eye, with: .color(detail), lineWidth: 1)
                return
            }
            var tail = Path()
            tail.move(to: CGPoint(x: 8, y: 16))
            tail.addQuadCurve(to: CGPoint(x: 3, y: alternate ? 7 : 10), control: CGPoint(x: 1, y: 17))
            canvas.stroke(tail, with: .color(fur), style: StrokeStyle(lineWidth: pet == .rabbit ? 4 : 2.5, lineCap: .round))
            ellipse(CGRect(x: 6, y: 11, width: 17, height: 10), fur)
            ellipse(CGRect(x: 11, y: 15, width: 9, height: 5), .white.opacity(0.35))
            ellipse(CGRect(x: alternate ? 7 : 9, y: 19, width: 5, height: 4), fur)
            ellipse(CGRect(x: alternate ? 19 : 17, y: 19, width: 5, height: 4), fur)
            if pet == .cat {
                triangle(CGPoint(x: 18, y: 11), CGPoint(x: 18, y: 3), CGPoint(x: 24, y: 8), fur)
                triangle(CGPoint(x: 23, y: 8), CGPoint(x: 27, y: 3), CGPoint(x: 28, y: 12), fur)
            } else if pet == .rabbit {
                ellipse(CGRect(x: 18, y: 0, width: 4, height: 12), fur)
                ellipse(CGRect(x: 24, y: 0, width: 4, height: 12), fur)
                ellipse(CGRect(x: 19, y: 2, width: 2, height: 7), .pink.opacity(0.65))
                ellipse(CGRect(x: 25, y: 2, width: 2, height: 7), .pink.opacity(0.65))
            } else {
                ellipse(CGRect(x: 17, y: 5, width: 9, height: 8), fur)
            }
            ellipse(CGRect(x: 18, y: 7, width: 12, height: 12), fur)
            if pet == .dog {
                ellipse(CGRect(x: 17, y: 7, width: 5, height: 9), detail.opacity(0.8))
            }
            ellipse(CGRect(x: 25, y: 13, width: 6, height: 4), .white.opacity(0.6))
            if blinking {
                var eye = Path()
                eye.move(to: CGPoint(x: 24, y: 11))
                eye.addLine(to: CGPoint(x: 27, y: 11))
                canvas.stroke(eye, with: .color(detail), lineWidth: 1)
            } else {
                ellipse(CGRect(x: 25, y: 10, width: 2, height: 2.5), detail)
            }
            ellipse(CGRect(x: 29, y: 13, width: 2, height: 2), detail)
        }
    }
}

private struct OverlaySizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}
