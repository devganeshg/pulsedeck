import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PulseDeckMac

/// Settings state for the picture shown in the overlay title.
@MainActor
final class OverlayPictureModel: ObservableObject {
    @Published private(set) var preview: NSImage?
    @Published private(set) var isCustom = false
    @Published var error: String?
    private let store: OverlayPictureStore
    private var observer: NSObjectProtocol?

    init(store: OverlayPictureStore = .shared) {
        self.store = store
        refresh()
        observer = NotificationCenter.default.addObserver(forName: OverlayPictureStore.didChange, object: store,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose Overlay Picture"
        panel.message = "The picture is cropped to a square and stored only on this Mac."
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.setPicture(from: url)
            error = nil
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func reset() {
        do {
            try store.reset()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func refresh() {
        preview = store.currentImage()
        isCustom = store.isCustom
    }
}

struct OverlayPictureSection: View {
    @StateObject private var picture = OverlayPictureModel()

    var body: some View {
        Section("Overlay picture") {
            HStack(spacing: 14) {
                Group {
                    if let image = picture.preview {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Circle().fill(.secondary.opacity(0.3))
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .accessibilityLabel(picture.isCustom ? "Custom overlay picture" : "PulseDeck logo")
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button("Choose Picture…", action: picture.choose)
                        Button("Reset to PulseDeck Logo", action: picture.reset).disabled(!picture.isCustom)
                    }
                    Text("Shown in the overlay title. Any image works; it is cropped to a square and stored only on this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = picture.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}
