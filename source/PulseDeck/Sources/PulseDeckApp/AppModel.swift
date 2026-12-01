import Foundation
import SwiftUI
import PulseDeckCore
import PulseDeckMac

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var snapshot: MetricSnapshot
    @Published private(set) var preferences: Preferences
    @Published private(set) var shortcutError: String?
    @Published private(set) var hookStatus = HookInstaller.Status.notInstalled
    @Published private(set) var hookError: String?
    @Published var hookPreview: HookInstaller.Preview?
    @Published var showHookPreviewContents = false
    @Published var navigationCopyNotice: String?
    private let hookInstaller = HookInstaller()
    @Published var preferencesTab = PreferencesTab.settings
    let loginItem = LoginItemService()
    private var hotkey: GlobalHotKey?
    enum PreferencesTab: Hashable { case settings, companions, diagnostics }
    var samplerDiagnostics: MetricCoordinator.Diagnostics? { coordinator?.diagnostics }
    @Published private(set) var sessions: [SessionRecord] = []
    @Published private(set) var sessionStoreError: String?
    @Published private(set) var sessionsLoaded = false
    @Published private(set) var claudeRunningCount: Int?
    @Published private(set) var notificationStatus = "Notifications off"
    @Published private(set) var notificationError: String?
    @Published private(set) var navigationNotice: String?
    @Published private(set) var navigationNeedsAccessibility = false
    var onNavigationRecovery: ((SessionRecord) -> Void)?
    var onNavigationRecoveryDismissal: (() -> Void)?
    var waitingSessions: [SessionRecord] { SessionPresentation.waiting(sessions) }
    var waitingCount: String { sessionStoreError == nil && sessionsLoaded ? "\(waitingSessions.count)" : "—" }
    private var sessionCoordinator: MacSessionCoordinator?
    private var notifications: NotificationService?
    private let navigator = SessionNavigator()
    private var live = false
    private var lifecycle: UInt64 = 0
    private var pendingNavigation: SessionIdentity?
    // The delegate owns controller and model; do not close a panel → view → model → panel cycle.
    unowned let overlay: OverlayController
    private var coordinator: MetricCoordinator?

    init(overlay: OverlayController) {
        self.overlay = overlay
        preferences = overlay.preferences
        let missing = MetricReading(value: nil, capturedAt: Date(), source: "Awaiting first live sample", availability: .unavailable)
        let processor = ProcessorMetrics(usage: missing, frequencyMHz: missing, temperatureC: missing)
        snapshot = MetricSnapshot(cpu: processor, gpu: processor, memory: nil, timestamp: Date())
        overlay.onPreferencesChanged = { [weak self] preferences in
            guard let self else { return }
            let changedInterval = self.preferences.refreshInterval != preferences.refreshInterval
            self.preferences = preferences
            if changedInterval { self.coordinator?.setRefreshInterval(preferences.refreshInterval) }
        }
    }

    func start() {
        guard !live else { return }
        live = true; lifecycle &+= 1
        let token = lifecycle
        if notifications == nil {
            notifications = NotificationService(onStatus: { [weak self] status in
                MainActor.assumeIsolated {
                    guard let self, self.live, self.lifecycle == token else { return }
                    self.notificationStatus = status.message; self.notificationError = status.error
                    if self.preferences.notificationsEnabled != status.enabled {
                        self.updatePreference(\.notificationsEnabled, status.enabled)
                    }
                }
            }, onNavigate: { [weak self] identity in
                MainActor.assumeIsolated {
                    guard let self, self.live, self.lifecycle == token else { return }
                    // Refresh before resolving a clicked ID: never navigate a stale notification payload.
                    self.pendingNavigation = identity
                    self.sessionCoordinator?.reload()
                }
            })
        }
        notifications?.restore(enabled: preferences.notificationsEnabled)
        if sessionCoordinator == nil {
            sessionCoordinator = MacSessionCoordinator { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self, self.live, self.lifecycle == token else { return }
                    self.sessionStoreError = result.error
                    if let records = result.records {
                        self.sessions = records; self.sessionsLoaded = true
                        self.notifications?.process(records)
                        if let identity = self.pendingNavigation {
                            self.pendingNavigation = nil
                            if let record = records.first(where: { $0.id == identity }) { self.navigate(record) }
                            else { self.navigationNotice = "The notified session is no longer in the current store. Nothing was opened." }
                        }
                    } else {
                        self.pendingNavigation = nil
                        self.notifications?.storeUnavailable()
                    }
                }
            }
        }
        sessionCoordinator?.start()
        if hotkey == nil {
            hotkey = GlobalHotKey { [weak self] in self?.overlay.toggleClickThrough() }
            if hotkey?.rebind(preferences.shortcut) != true { shortcutError = hotkey?.error }
        }
        if coordinator == nil {
            let interval = preferences.refreshInterval
            coordinator = MetricCoordinator(intervals: .init(cpu: interval, memory: interval, gpu: interval),
                callbackQueue: .main, onUpdate: { [weak self] snapshot in
                    // The coordinator validates lifecycle immediately before delivery on
                    // its serial main-target queue. Publish there, not in a second queued
                    // block which could outlive a wake/stop invalidation.
                    MainActor.assumeIsolated {
                        self?.snapshot = snapshot
                        self?.claudeRunningCount = ClaudeProcessMonitor.currentCount()
                    }
                })
        }
        claudeRunningCount = ClaudeProcessMonitor.currentCount()
        coordinator?.start()
    }

    func updatePreference<Value>(_ path: WritableKeyPath<Preferences, Value>, _ value: Value) {
        var next = preferences
        next[keyPath: path] = value
        overlay.applyPreferences(next)
    }

    func setShortcut(_ shortcut: Shortcut) {
        guard hotkey?.rebind(shortcut) == true else {
            shortcutError = hotkey?.error ?? "Shortcut service is not running. Menu recovery remains available."
            return
        }
        shortcutError = nil
        updatePreference(\.shortcut, shortcut)
    }

    func refreshHookStatus() { hookStatus = hookInstaller.status() }

    func previewHooks(_ operation: HookConfiguration.Operation) {
        hookError = nil
        hookPreview = nil
        do { hookPreview = try hookInstaller.preview(operation) }
        catch { hookError = hookFailureMessage(error) }
        refreshHookStatus()
    }

    /// Only the confirmation sheet calls this. Launch and status refresh never apply.
    func confirmHookPreview() {
        guard let preview = hookPreview else { return }
        hookPreview = nil // Discard sensitive preview bytes on confirmation or failure.
        do { try hookInstaller.apply(preview); hookError = nil }
        catch { hookError = hookFailureMessage(error) }
        refreshHookStatus()
    }

    private func hookFailureMessage(_ error: Error) -> String {
        if error is HookConfiguration.Failure { return "Claude settings contain invalid JSON or hook structure. They were not rewritten. Repair them before previewing again." }
        if let error = error as? HookInstaller.Failure { return error.localizedDescription }
        return "Claude settings operation failed (\((error as NSError).code)). Check file permissions and policy, then preview again. No escalation was attempted."
    }

    func setNotificationsEnabled(_ enabled: Bool) {
        updatePreference(\.notificationsEnabled, enabled)
        notificationStatus = enabled ? "Checking notification permission…" : "Notifications off"
        notificationError = nil
        notifications?.setEnabled(enabled)
    }

    func navigate(_ record: SessionRecord) {
        guard sessionStoreError == nil, let current = sessions.first(where: { $0.id == record.id }) else {
            navigationNotice = "Session store is unavailable or this session has expired. Nothing was opened."
            return
        }
        let token = lifecycle
        navigator.navigate(current) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.live, self.lifecycle == token else { return }
                self.navigationNotice = result.notice
                self.navigationNeedsAccessibility = result.needsAccessibility
                if result.needsRecovery { self.onNavigationRecovery?(current) }
                else { self.onNavigationRecoveryDismissal?() }
            }
        }
        // Opening is not a reply. Only actual hook activity changes session state.
    }

    func showRecovery(_ record: SessionRecord) {
        guard live, sessionStoreError == nil, let current = sessions.first(where: { $0.id == record.id }) else {
            navigationNotice = "Session store is unavailable or this session has expired. Nothing was opened."
            return
        }
        onNavigationRecovery?(current)
    }

    func grantAccessibility() { navigator.grantAccessibility() }
    /// Hides the waits currently shown; a genuinely new wait from the same session reappears.
    func clearAllWaiting() {
        guard sessionStoreError == nil, !waitingSessions.isEmpty else { return }
        let token = lifecycle
        sessionCoordinator?.clearWaiting(waitingSessions) { [weak self] removed in
            MainActor.assumeIsolated {
                guard let self, self.live, self.lifecycle == token else { return }
                self.navigationNotice = removed.map { "Cleared \($0) waiting record\($0 == 1 ? "" : "s")." }
                    ?? "Waiting records could not be cleared. The store is unavailable."
            }
        }
    }
    func retryNavigation(_ record: SessionRecord) { navigate(record) }
    func resumeInTerminal(_ record: SessionRecord) {
        guard let current = sessions.first(where: { $0.id == record.id }), sessionStoreError == nil else {
            navigationNotice = "Session is no longer available. No resume command was sent."; return
        }
        let token = lifecycle
        navigator.resumeInTerminal(current) { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.live, self.lifecycle == token else { return }
                self.navigationNotice = error ?? "Resume command sent to Terminal. Session focus and execution success are not verified; waiting state is unchanged."
            }
        }
    }
    func stop() {
        live = false; lifecycle &+= 1; pendingNavigation = nil
        hotkey?.stop(); hotkey = nil; coordinator?.stop()
        sessionCoordinator?.stop(); sessionCoordinator = nil
        notifications?.stop(); notifications = nil; navigator.stop()
    }
    deinit { coordinator?.stop(); sessionCoordinator?.stop(); notifications?.stop() }
}
