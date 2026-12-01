import AppKit
import SwiftUI
import PulseDeckCore
import PulseDeckMac

struct PreferencesRootView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        TabView(selection: $model.preferencesTab) {
            SettingsView(model: model, loginItem: model.loginItem)
                .tabItem { Text("Settings") }.tag(AppModel.PreferencesTab.settings)
            DiagnosticsView(model: model)
                .tabItem { Text("Diagnostics") }.tag(AppModel.PreferencesTab.diagnostics)
        }.padding(16).frame(width: 580, height: 610)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var loginItem: LoginItemService

    var body: some View {
        Form {
            Section("Overlay") {
                opacity("Interactive opacity", path: \.interactiveOpacity)
                opacity("Click-through opacity", path: \.clickThroughOpacity)
                Picker("Refresh interval", selection: binding(\.refreshInterval)) {
                    ForEach(Preferences.refreshIntervals, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                }
                Toggle("Compact capsule", isOn: binding(\.compact))
                Toggle("Click-through", isOn: binding(\.clickThrough))
            }
            Section("Companion") {
                HStack(spacing: 8) {
                    ForEach(CompanionPet.allCases, id: \.self) { pet in
                        let selected = model.preferences.companionPet == pet
                        Button { model.updatePreference(\.companionPet, pet) } label: {
                            VStack(spacing: 4) {
                                if pet == .hidden {
                                    Image(systemName: "eye.slash").font(.system(size: 17)).frame(width: 40, height: 30)
                                } else {
                                    CompanionArtwork(pet: pet).frame(width: 40, height: 30)
                                }
                                Text(pet.label).font(.caption)
                            }
                            .frame(width: 68, height: 58)
                            .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 1.5 : 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(pet.label) companion\(selected ? ", selected" : "")")
                        .help("Select \(pet.label.lowercased()) companion")
                    }
                }
            }
            OverlayPictureSection()
            Section("Toggle click-through shortcut") {
                ShortcutRecorder(shortcut: model.preferences.shortcut, onRecord: model.setShortcut)
                    .frame(height: 32)
                Text("Click the recorder, then press a key with Command, Option, or Control. Escape cancels. No global typing capture or input-monitoring permission.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = model.shortcutError { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Section("Launch at login") {
                Toggle("Launch \(ProductIdentity.appName) at login", isOn: Binding(get: { loginItem.isEnabled }, set: loginItem.setEnabled))
                Text(loginItem.status.rawValue).font(.caption)
                if let error = loginItem.error { Text(error).font(.caption).foregroundStyle(.red) }
                HStack {
                    Button("Refresh status", action: loginItem.refresh)
                    Button("Open Login Items Settings", action: loginItem.openLoginItemsSettings)
                }
                Text("Requires an installed app bundle. A development swift run does not verify launch at login.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Claude integration") {
                Toggle("Notify when a session needs input", isOn: Binding(
                    get: { model.preferences.notificationsEnabled }, set: model.setNotificationsEnabled))
                Text(model.notificationStatus).font(.caption).foregroundStyle(.secondary)
                if let error = model.notificationError { Text(error).font(.caption).foregroundStyle(.red) }
                Button("Open Notification Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Text("Only enabling this switch requests alert and sound permission. Launch never requests access; denied permission must be changed manually.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Install hooks…") { model.previewHooks(.install) }
                    Button("Uninstall hooks…") { model.previewHooks(.uninstall) }
                    Button("Refresh status", action: model.refreshHookStatus)
                }
                Text(model.hookStatus.rawValue).font(.caption)
                if let error = model.hookError { Text(error).font(.caption).foregroundStyle(.red) }
                Text("Preview first; only Confirm changes Claude settings. No installation occurs at launch. Enterprise policy or unsafe file paths are not bypassed.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Monitoring is best-effort. Asynchronous hooks may arrive late, out of order, or be dropped; waits are not authoritative current status. When process liveness is unknown, records expire after seven days without activity, so unclean exits may leave stale waits. Clicking a waiting row does not clear it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { loginItem.refresh(); model.refreshHookStatus() }
        .sheet(item: $model.hookPreview) { preview in
            HookPreviewSheet(preview: preview, showContents: Binding(
                get: { model.showHookPreviewContents },
                set: { model.showHookPreviewContents = $0 }),
                confirm: model.confirmHookPreview,
                cancel: { model.hookPreview = nil })
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { model.preferences[keyPath: path] }, set: { model.updatePreference(path, $0) })
    }
    private func opacity(_ title: String, path: WritableKeyPath<Preferences, Double>) -> some View {
        HStack {
            Text(title).frame(width: 150, alignment: .leading)
            Slider(value: binding(path), in: 0.1...1).accessibilityLabel(title)
            Text(model.preferences[keyPath: path], format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().frame(width: 42, alignment: .trailing)
        }
    }
}

private struct HookPreviewSheet: View {
    let preview: HookInstaller.Preview
    let showContents: Binding<Bool>
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(preview.operation == .install ? "Install Claude hooks" : "Uninstall Claude hooks").font(.headline)
            Text(preview.summary).fixedSize(horizontal: false, vertical: true)
            Text("Original: \(preview.originalExists ? "existing settings file" : "no settings file"). Settings are re-read before applying; any byte change requires another preview.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Full settings may contain credentials. Contents stay in this local preview, not diagnostic logs. The backup is private and is not shown here.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Show full before/after settings (sensitive)", isOn: showContents)
            if showContents.wrappedValue {
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("BEFORE").bold()
                        Text(preview.originalBytes.map { String(decoding: $0, as: UTF8.self) } ?? "(file absent)")
                        Divider()
                        Text("AFTER").bold()
                        Text(preview.proposedBytes.map { String(decoding: $0, as: UTF8.self) } ?? "(file remains absent)")
                    }.font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 300).padding(8).background(Color.primary.opacity(0.04))
            }
            HStack {
                Spacer()
                Button(preview.isNoOp ? "Close" : "Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Confirm", action: confirm).disabled(preview.isNoOp)
            }
        }.padding(20).frame(width: 680)
    }
}

/// First-responder keyDown only. No local/global event monitor remains active after
/// focus leaves this control, so text entered in other windows is never recorded.
private struct ShortcutRecorder: NSViewRepresentable {
    let shortcut: Shortcut
    let onRecord: (Shortcut) -> Void
    func makeNSView(context: Context) -> ShortcutRecordButton { ShortcutRecordButton() }
    func updateNSView(_ view: ShortcutRecordButton, context: Context) {
        view.shortcut = shortcut; view.onRecord = onRecord; view.updateTitle()
    }
}

private final class ShortcutRecordButton: NSButton {
    var shortcut = Shortcut()
    var onRecord: ((Shortcut) -> Void)?
    private var recording = false
    override var acceptsFirstResponder: Bool { true }
    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self; action = #selector(beginRecording)
        setAccessibilityLabel("Record click-through shortcut")
        updateTitle()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func updateTitle() { title = recording ? "Press shortcut… (Escape cancels)" : ShortcutPresentation.label(for: shortcut) + " — Record…" }
    @objc private func beginRecording() {
        guard window?.makeFirstResponder(self) == true else { return }
        recording = true; updateTitle()
    }
    override func resignFirstResponder() -> Bool {
        recording = false; updateTitle()
        return super.resignFirstResponder()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, window?.firstResponder === self, window?.isKeyWindow == true else {
            return super.performKeyEquivalent(with: event)
        }
        keyDown(with: event); return true
    }
    override func keyDown(with event: NSEvent) {
        guard recording, window?.firstResponder === self, window?.isKeyWindow == true else {
            super.keyDown(with: event); return
        }
        if event.keyCode == 53 { recording = false; updateTitle(); return }
        let flags = event.modifierFlags
        let candidate = Shortcut(keyCode: event.keyCode, command: flags.contains(.command), shift: flags.contains(.shift),
            option: flags.contains(.option), control: flags.contains(.control))
        guard candidate.isValid, ShortcutPresentation.keyEquivalent(for: candidate.keyCode) != nil else {
            title = "Use Command, Option, or Control + a supported key"; return
        }
        recording = false
        onRecord?(candidate)
        updateTitle()
    }
}
