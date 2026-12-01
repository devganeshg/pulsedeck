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
            if model.preferences.compact { capsuleLayout } else { surface(card) }
        }
        .foregroundStyle(.white.opacity(0.9))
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

    private func surface<Content: View>(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial)
            .background(model.preferences.compact
                ? Color(red: 0.09, green: 0.075, blue: 0.13).opacity(0.96)
                : Color(red: 0.055, green: 0.06, blue: 0.065).opacity(0.94))
            .clipShape(RoundedRectangle(cornerRadius: model.preferences.compact ? 18 : 8))
            .overlay {
                RoundedRectangle(cornerRadius: model.preferences.compact ? 18 : 8)
                    .strokeBorder(model.preferences.compact ? .white.opacity(0.18) : .white.opacity(0.12), lineWidth: 0.5)
            }
    }

    private var companionWidth: CGFloat { CGFloat(model.preferences.companionSize.width) }
    private var companionHeight: CGFloat { companionWidth * 0.75 + 4 }

    @ViewBuilder
    private var capsuleLayout: some View {
        if model.preferences.companionPet == .hidden || model.preferences.companionPlacement == .hidden {
            surface(capsule)
        } else if model.preferences.companionPlacement == .beside {
            HStack(spacing: 4) {
                surface(capsule)
                CapsuleCompanion(pet: model.preferences.companionPet, travelWidth: max(60, companionWidth + 28),
                                 artworkWidth: companionWidth, animationsEnabled: model.preferences.companionAnimations)
            }
        } else {
            surface(capsule)
                .padding(.top, companionHeight)
                .overlay(alignment: .top) {
                    GeometryReader { geometry in
                        CapsuleCompanion(pet: model.preferences.companionPet, travelWidth: geometry.size.width,
                                         artworkWidth: companionWidth, animationsEnabled: model.preferences.companionAnimations)
                    }
                    .frame(height: companionHeight)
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

private final class CompanionInteraction: ObservableObject {
    @Published var greetingStartedAt: Date?
    @Published var wokeAt: Date?
}

private struct CapsuleCompanion: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var interaction = CompanionInteraction()
    let pet: CompanionPet
    let travelWidth: CGFloat
    let artworkWidth: CGFloat
    let animationsEnabled: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion || !animationsEnabled ? 5 : 1)) { context in
            let idle = [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
                .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
                .min() ?? 0
            let resting = idle >= 90
            let greeting = interaction.greetingStartedAt.map { context.date.timeIntervalSince($0) < 3 } ?? false
            let waking = interaction.wokeAt.map { context.date.timeIntervalSince($0) < 4 } ?? false
            let sampleDate = greeting ? (interaction.greetingStartedAt ?? context.date) : context.date
            let frame = CompanionAnimation.frame(elapsed: sampleDate.timeIntervalSinceReferenceDate,
                                                  idleSeconds: idle, reduceMotion: reduceMotion || !animationsEnabled,
                                                  greeting: greeting, waking: waking)
            let position: CGFloat = 12 + max(0, travelWidth - artworkWidth - 24) * CGFloat(frame.progress)
            Button { interaction.greetingStartedAt = Date() } label: {
                CompanionArtwork(pet: pet, pose: frame.pose,
                                 alternate: greeting ? (!reduceMotion && animationsEnabled && Int(context.date.timeIntervalSinceReferenceDate) % 2 == 0) : frame.alternate,
                                 blinking: !reduceMotion && animationsEnabled && frame.pose != .walking && frame.alternate)
                    .frame(width: artworkWidth, height: artworkWidth * 0.75)
                    .contentShape(Rectangle())
            }
                .buttonStyle(.plain)
                .scaleEffect(x: frame.facingRight ? 1 : -1, y: 1)
                .offset(x: position, y: 3)
                .animation(resting || reduceMotion || !animationsEnabled || greeting ? nil : .linear(duration: 1), value: position)
                .frame(width: travelWidth, height: artworkWidth * 0.75 + 4, alignment: .topLeading)
                .help("Greet \(pet.label.lowercased())")
                .accessibilityLabel("Greet \(pet.label.lowercased()) companion, \(frame.pose.rawValue)")
                .onChange(of: resting) { sleeping in
                    if !sleeping { interaction.wokeAt = context.date }
                }
        }
        .frame(width: travelWidth, height: artworkWidth * 0.75 + 4)
    }

}

struct CompanionArtwork: View {
    let pet: CompanionPet
    var pose: CompanionAnimation.Pose = .sitting
    var alternate = false
    var blinking = false

    private var fur: Color {
        switch pet {
        case .cat: return Color(red: 0.98, green: 0.62, blue: 0.28)
        case .dog: return Color(red: 0.75, green: 0.53, blue: 0.36)
        case .rabbit: return Color(red: 0.75, green: 0.79, blue: 0.87)
        case .fox: return Color(red: 0.94, green: 0.35, blue: 0.16)
        case .panda: return Color(red: 0.92, green: 0.94, blue: 0.95)
        case .bear: return Color(red: 0.66, green: 0.42, blue: 0.25)
        case .squirrel: return Color(red: 0.69, green: 0.34, blue: 0.19)
        case .robot, .penguin, .jelly, .hidden: return .clear
        }
    }

    @ViewBuilder
    var body: some View {
        if pet == .robot || pet == .penguin || pet == .jelly {
            OriginalCompanionArtwork(pet: pet, pose: pose, alternate: alternate, blinking: blinking)
        } else {
            animalArtwork
        }
    }

    private var animalArtwork: some View {
        Canvas { canvas, size in
            let scale = min(size.width / 32, size.height / 24)
            canvas.translateBy(x: (size.width - 32 * scale) / 2, y: (size.height - 24 * scale) / 2)
            canvas.scaleBy(x: scale, y: scale)
            let detail = Color(red: 0.24, green: 0.18, blue: 0.22)
            let paw = pet == .panda ? detail : fur
            func ellipse(_ rect: CGRect, _ color: Color) { canvas.fill(Path(ellipseIn: rect), with: .color(color)) }
            func triangle(_ first: CGPoint, _ second: CGPoint, _ third: CGPoint, _ color: Color) {
                var path = Path()
                path.move(to: first); path.addLine(to: second); path.addLine(to: third); path.closeSubpath()
                canvas.fill(path, with: .color(color))
            }
            guard pet != .hidden else { return }
            if pose == .sleeping {
                ellipse(CGRect(x: 4, y: 12, width: 23, height: 10), fur)
                ellipse(CGRect(x: 18, y: 12, width: 11, height: 9), fur)
                ellipse(CGRect(x: 7, y: 15, width: 13, height: 5), .white.opacity(0.35))
                if pet == .panda || pet == .bear {
                    ellipse(CGRect(x: 19, y: 10, width: 5, height: 5), pet == .panda ? detail : fur)
                    if pet == .panda { ellipse(CGRect(x: 22, y: 14, width: 5, height: 5), detail.opacity(0.8)) }
                } else if pet == .fox {
                    triangle(CGPoint(x: 20, y: 15), CGPoint(x: 21, y: 9), CGPoint(x: 26, y: 15), fur)
                    ellipse(CGRect(x: 3, y: 17, width: 6, height: 4), .white)
                } else if pet == .squirrel {
                    ellipse(CGRect(x: 2, y: 8, width: 9, height: 13), fur)
                }
                var eye = Path()
                eye.move(to: CGPoint(x: 22, y: 16))
                eye.addQuadCurve(to: CGPoint(x: 26, y: 16), control: CGPoint(x: 24, y: 18))
                canvas.stroke(eye, with: .color(pet == .panda ? .white : detail), lineWidth: 1)
                return
            }
            let seated = pose == .sitting || pose == .grooming || pose == .greeting
            let stepping = pose == .walking && alternate
            if pet == .squirrel {
                ellipse(CGRect(x: 2, y: stepping ? 2 : 4, width: 10, height: 17), fur)
                ellipse(CGRect(x: 4, y: stepping ? 4 : 6, width: 5, height: 10), .white.opacity(0.2))
            } else if pet == .bear || pet == .panda {
                ellipse(CGRect(x: 4, y: 15, width: 6, height: 5), fur)
            } else {
                let tipHeight: CGFloat = stepping || pose == .greeting ? 7 : 10
                var tail = Path()
                tail.move(to: CGPoint(x: 8, y: 16))
                tail.addQuadCurve(to: CGPoint(x: 3, y: tipHeight), control: CGPoint(x: 1, y: 17))
                canvas.stroke(tail, with: .color(fur), style: StrokeStyle(lineWidth: pet == .fox ? 5 : (pet == .rabbit ? 4 : 2.5), lineCap: .round))
                if pet == .fox { ellipse(CGRect(x: 0.5, y: tipHeight - 2, width: 5, height: 5), .white) }
            }
            if seated {
                ellipse(CGRect(x: 9, y: 10, width: 14, height: 13), fur)
                ellipse(CGRect(x: 15, y: 14, width: 6, height: 7), .white.opacity(0.35))
                ellipse(CGRect(x: 10, y: 20, width: 7, height: 3), paw)
                ellipse(CGRect(x: 20, y: 20, width: 5, height: 3), paw)
            } else if pose == .stretching {
                ellipse(CGRect(x: 5, y: 12, width: 13, height: 8), fur)
                ellipse(CGRect(x: 13, y: 16, width: 12, height: 5), fur)
                ellipse(CGRect(x: 5, y: 18, width: 4, height: 5), paw)
                ellipse(CGRect(x: 22, y: 21, width: 8, height: 2), paw)
            } else {
                ellipse(CGRect(x: 6, y: 11, width: 17, height: 10), fur)
                ellipse(CGRect(x: 11, y: 15, width: 9, height: 5), .white.opacity(0.35))
                ellipse(CGRect(x: stepping ? 7 : 9, y: 19, width: 5, height: 4), paw)
                ellipse(CGRect(x: stepping ? 19 : 17, y: 19, width: 5, height: 4), paw)
            }
            if pose == .stretching { canvas.translateBy(x: 0, y: 3) }
            if pose == .looking && alternate { canvas.translateBy(x: -2, y: -1) }
            if pet == .cat || pet == .fox {
                triangle(CGPoint(x: 18, y: 11), CGPoint(x: 18, y: 3), CGPoint(x: 24, y: 8), fur)
                triangle(CGPoint(x: 23, y: 8), CGPoint(x: 27, y: 3), CGPoint(x: 28, y: 12), fur)
                if pet == .fox {
                    triangle(CGPoint(x: 19, y: 8), CGPoint(x: 19, y: 4), CGPoint(x: 22, y: 8), detail)
                    triangle(CGPoint(x: 25, y: 8), CGPoint(x: 27, y: 4), CGPoint(x: 27, y: 9), detail)
                }
            } else if pet == .rabbit {
                ellipse(CGRect(x: 18, y: 0, width: 4, height: 12), fur)
                ellipse(CGRect(x: 24, y: 0, width: 4, height: 12), fur)
                ellipse(CGRect(x: 19, y: 2, width: 2, height: 7), .pink.opacity(0.65))
                ellipse(CGRect(x: 25, y: 2, width: 2, height: 7), .pink.opacity(0.65))
            } else if pet == .panda || pet == .bear || pet == .squirrel {
                ellipse(CGRect(x: 17, y: 4, width: 6, height: 7), pet == .panda ? detail : fur)
                ellipse(CGRect(x: 25, y: 4, width: 6, height: 7), pet == .panda ? detail : fur)
            } else {
                ellipse(CGRect(x: 17, y: 5, width: 9, height: 8), fur)
            }
            ellipse(CGRect(x: 18, y: 7, width: 12, height: 12), fur)
            if pet == .dog {
                ellipse(CGRect(x: 17, y: 7, width: 5, height: 9), detail.opacity(0.8))
            }
            ellipse(CGRect(x: 25, y: 13, width: 6, height: 4), .white.opacity(0.6))
            if pet == .panda { ellipse(CGRect(x: 23, y: 9, width: 5, height: 6), detail) }
            if blinking {
                var eye = Path()
                eye.move(to: CGPoint(x: 24, y: 11))
                eye.addLine(to: CGPoint(x: 27, y: 11))
                canvas.stroke(eye, with: .color(pet == .panda ? .white : detail), lineWidth: 1)
            } else {
                ellipse(CGRect(x: 25, y: 10, width: 2, height: 2.5), pet == .panda ? .white : detail)
            }
            ellipse(CGRect(x: 29, y: 13, width: 2, height: 2), detail)
            if pose == .grooming {
                ellipse(CGRect(x: 23, y: alternate ? 13 : 16, width: 5, height: 5), paw)
                ellipse(CGRect(x: 27, y: 16, width: 3, height: 1.5), .pink)
            } else if pose == .greeting {
                ellipse(CGRect(x: 13, y: alternate ? 5 : 8, width: 5, height: 6), paw)
                ellipse(CGRect(x: 14, y: alternate ? 6 : 9, width: 3, height: 3), .pink.opacity(0.65))
            }
        }
    }
}

private struct OverlaySizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}
