import SwiftUI
import PulseDeckCore

private final class CompanionGalleryState: ObservableObject {
    @Published var category = "All"
    @Published var hovered: CompanionPet?
}

struct CompanionsView: View {
    @ObservedObject var model: AppModel
    @StateObject private var gallery = CompanionGalleryState()
    private let categories = ["All", "Animals", "Robots", "Fantasy"]

    private var companions: [CompanionPet] {
        let originals: [CompanionPet] = [.robot, .penguin, .jelly]
        let catalog = originals + CompanionPet.allCases.filter { !originals.contains($0) }
        return catalog.filter { pet in
            switch gallery.category {
            case "Robots": return pet == .robot
            case "Fantasy": return pet == .jelly
            case "Animals": return pet != .robot && pet != .jelly && pet != .hidden
            default: return true
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Companions").font(.title2.weight(.semibold))
                Spacer()
                Label(model.preferences.companionPet.label, systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("Position", selection: Binding(
                get: { model.preferences.companionPlacement },
                set: { model.updatePreference(\.companionPlacement, $0) })) {
                ForEach(CompanionPlacement.allCases, id: \.self) { placement in
                    Text(placement.label).tag(placement)
                }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 16) {
                Picker("Size", selection: Binding(
                    get: { model.preferences.companionSize },
                    set: { model.updatePreference(\.companionSize, $0) })) {
                    ForEach(CompanionSize.allCases, id: \.self) { size in Text(size.label).tag(size) }
                }
                .pickerStyle(.segmented)
                Toggle("Animate", isOn: Binding(
                    get: { model.preferences.companionAnimations },
                    set: { model.updatePreference(\.companionAnimations, $0) }))
                    .toggleStyle(.switch)
                    .fixedSize()
            }
            Picker("Category", selection: $gallery.category) {
                ForEach(categories, id: \.self) { category in Text(category).tag(category) }
            }
            .pickerStyle(.segmented)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                    ForEach(companions, id: \.self) { pet in
                        let selected = model.preferences.companionPet == pet
                        Button { model.updatePreference(\.companionPet, pet) } label: {
                            VStack(spacing: 8) {
                                CompanionGalleryPreview(pet: pet, active: gallery.hovered == pet && model.preferences.companionAnimations)
                                    .frame(width: 64, height: 48)
                                Text(pet.label).font(.callout.weight(.medium))
                            }
                            .frame(maxWidth: .infinity, minHeight: 100, maxHeight: 100)
                            .background(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 1.5 : 0.5))
                            .overlay(alignment: .topTrailing) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor).padding(8)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(pet.label) companion\(selected ? ", selected" : "")")
                        .help("Select \(pet.label.lowercased()) companion")
                        .onHover { hovering in
                            if hovering { gallery.hovered = pet }
                            else if gallery.hovered == pet { gallery.hovered = nil }
                        }
                    }
                }
                .padding(2)
            }
        }
        .padding(12)
    }
}

private struct CompanionGalleryPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pet: CompanionPet
    let active: Bool

    var body: some View {
        if pet == .hidden {
            Image(systemName: "eye.slash").font(.system(size: 26)).foregroundStyle(.secondary)
        } else if active && !reduceMotion {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let frame = CompanionAnimation.frame(elapsed: context.date.timeIntervalSinceReferenceDate, idleSeconds: 0)
                CompanionArtwork(pet: pet, pose: frame.pose, alternate: frame.alternate, blinking: frame.pose != .walking && frame.alternate)
                    .scaleEffect(x: frame.facingRight ? 1 : -1, y: 1)
            }
        } else {
            CompanionArtwork(pet: pet)
        }
    }
}