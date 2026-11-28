import Foundation
import Dispatch
import PulseDeckCore

public enum NotificationAuthorization { case notDetermined, authorized, denied, unavailable }
public struct SessionNotification {
    public let identifier: String
    public let title: String
    public let body: String
    public let identity: SessionIdentity
}
public protocol NotificationBackend: AnyObject {
    var onResponse: ((SessionIdentity) -> Void)? { get set }
    var foregroundAllowed: (() -> Bool)? { get set }
    func status(_ completion: @escaping (NotificationAuthorization) -> Void)
    func requestAuthorization(_ completion: @escaping (Bool, Error?) -> Void)
    func add(_ notification: SessionNotification, completion: @escaping (Error?) -> Void)
    func cancel(_ identifiers: [String])
}

/// All I/O and state transitions are serial and off-main. Only UI callbacks use callbackQueue.
public final class NotificationService {
    public struct Status: Equatable {
        public let enabled: Bool
        public let message: String
        public let error: String?
    }
    private let queue = DispatchQueue(label: "PulseDeck.notifications")
    private let specific = DispatchSpecificKey<Int>()
    private let callbackQueue: DispatchQueue
    private let gate = NSRecursiveLock()
    private var lifecycle: UInt64 = 0
    private var stopped = false
    private let directory: URL
    private let factory: () -> NotificationBackend?
    private let now: () -> Date
    private let onStatus: (Status) -> Void
    private let onNavigate: (SessionIdentity) -> Void
    private var backend: NotificationBackend?
    private var ledgerStore: NotificationDeliveryStore?
    private var ledger = NotificationDeduper()
    private var loaded = false
    private var wanted = false
    private var epoch: UInt64 = 0
    private var authorizing = false
    private var statusRevision: UInt64 = 0
    private var current = Status(enabled: false, message: "Notifications off", error: nil)
    private var records: [SessionRecord] = []
    private var hasSnapshot = false
    private var inflight: [NotificationDeduper.Key: String] = [:]
    private var retryAfter: [NotificationDeduper.Key: Date] = [:]
    private var submitted: Set<String> = []

    public init(directory: URL = SessionStore.defaultDirectory, callbackQueue: DispatchQueue = .main,
                backend: (() -> NotificationBackend?)? = nil,
                now: @escaping () -> Date = Date.init,
                onStatus: @escaping (Status) -> Void = { _ in }, onNavigate: @escaping (SessionIdentity) -> Void = { _ in }) {
        self.directory = directory; self.callbackQueue = callbackQueue; factory = backend ?? { SystemNotificationBackend.makeIfBundled() }
        self.now = now; self.onStatus = onStatus; self.onNavigate = onNavigate
        queue.setSpecific(key: specific, value: 1)
    }
    public var status: Status { queue.sync { current } }
    // Deterministic custom-runner barrier, never used by the UI.
    func flush() { for _ in 0..<4 { queue.sync {} } }
    public func restore(enabled: Bool) { perform { self.configure(enabled, explicit: false) } }
    public func setEnabled(_ enabled: Bool) { perform { self.configure(enabled, explicit: true) } }
    public func process(_ records: [SessionRecord]) {
        perform {
            self.records = records
            self.hasSnapshot = true
            let valid = Set(records.filter(\.isWaiting).map(NotificationDeduper.Key.init))
            for (key, identifier) in self.inflight where !valid.contains(key) {
                self.backend?.cancel([identifier]); self.inflight.removeValue(forKey: key)
            }
            self.retryAfter = self.retryAfter.filter { valid.contains($0.key) }
            guard self.current.enabled else { return }
            self.deliver()
        }
    }
    public func storeUnavailable() {
        perform {
            self.hasSnapshot = false
            self.records.removeAll()
            self.backend?.cancel(Array(self.inflight.values))
            self.inflight.removeAll()
            // Do not prune persisted history on a failed read: this is not an empty store.
        }
    }
    public func stop() {
        gate.lock(); lifecycle &+= 1; stopped = true; gate.unlock()
        perform {
            self.epoch &+= 1; self.wanted = false; self.authorizing = false
            self.backend?.cancel(Array(self.inflight.values)); self.inflight.removeAll()
            self.current = Status(enabled: false, message: "Notifications stopped", error: nil)
        }
    }
    private func perform(_ body: @escaping () -> Void) {
        if DispatchQueue.getSpecific(key: specific) != nil { body() } else { queue.async(execute: body) }
    }
    private func configure(_ enabled: Bool, explicit: Bool) {
        if !enabled {
            epoch &+= 1; wanted = false
            backend?.cancel(Array(submitted)); submitted.removeAll(); inflight.removeAll()
            publish(false, "Notifications off"); return
        }
        gate.lock(); stopped = false; gate.unlock()
        if wanted && (authorizing || current.enabled) { return }
        wanted = true; epoch &+= 1
        if authorizing { return } // A single outstanding system prompt serves the latest explicit intent.
        let token = epoch
        guard prepare() else { wanted = false; return }
        backend?.status { [weak self] authorization in
            self?.perform { [weak self] in
                guard let self, self.epoch == token, self.wanted else { return }
                switch authorization {
                case .authorized:
                    self.publish(true, "Notifications authorized"); self.deliver()
                case .notDetermined where explicit:
                    self.authorizing = true
                    self.backend?.requestAuthorization { [weak self] granted, error in
                        self?.perform { [weak self] in
                            guard let self else { return }
                            self.authorizing = false
                            self.gate.lock(); let stopped = self.stopped; self.gate.unlock()
                            guard self.wanted, !stopped else { return }
                            if granted && error == nil { self.publish(true, "Notifications authorized"); self.deliver() }
                            else { self.wanted = false; self.publish(false, "Notifications off", error: "Notification permission was not granted. Change it manually in System Settings.") }
                        }
                    }
                case .notDetermined:
                    self.wanted = false; self.publish(false, "Notifications off — enable to request permission")
                case .denied:
                    self.wanted = false; self.publish(false, "Notifications denied", error: "Notifications are denied. Enable them manually in System Settings; \(ProductIdentity.appName) will not re-prompt.")
                case .unavailable:
                    self.wanted = false; self.publish(false, "Notifications unavailable", error: "Notification service is unavailable for this application.")
                }
            }
        }
    }
    private func prepare() -> Bool {
        do {
            if !loaded {
                let store = try NotificationDeliveryStore(directory: directory)
                ledger = try store.load(); ledgerStore = store; loaded = true
            }
        } catch { publish(false, "Notifications unavailable", error: "Private notification delivery history could not be read. No notification was sent."); return false }
        if backend == nil {
            backend = factory()
            backend?.onResponse = { [weak self] identity in self?.deliverClick(identity) }
            backend?.foregroundAllowed = { [weak self] in self?.status.enabled ?? false }
        }
        guard backend != nil else {
            publish(false, "Notifications unavailable", error: "Notifications require a runnable app bundle; this command-line launch cannot use Notification Center.")
            return false
        }
        return true
    }
    private func deliver() {
        guard current.enabled, wanted, hasSnapshot else { return }
        let before = ledger
        ledger.prune(active: records, at: now())
        if ledger != before {
            do { try ledgerStore?.save(ledger) }
            catch { publish(false, "Notifications unavailable", error: "Private notification history could not be saved."); return }
        }
        for record in records where ledger.shouldDeliver(record) {
            let key = NotificationDeduper.Key(record)
            guard inflight[key] == nil, (retryAfter[key] ?? .distantPast) <= now() else { continue }
            // Never evict an active delivered key just to admit another notification: that
            // would repeatedly notify the evicted session. Defer excess identities honestly.
            let tracked = Set(ledger.keys.map(\.identity)).union(inflight.keys.map(\.identity))
            guard tracked.contains(key.identity) || tracked.count < 512 else {
                publish(true, "Notification capacity reached", error: "Notification history is at its 512 active-session limit. Additional notifications are deferred; all sessions remain visible in the card.")
                continue
            }
            let identifier = "PulseDeck-" + UUID().uuidString
            let token = epoch
            inflight[key] = identifier; submitted.insert(identifier)
            let note = SessionNotification(identifier: identifier, title: ProductIdentity.appName,
                body: "\(SessionPresentation.project(record)) · \(SessionPresentation.reason(record))", identity: record.id)
            backend?.add(note) { [weak self] error in
                self?.perform { [weak self] in
                    guard let self else { return }
                    guard self.epoch == token, self.current.enabled, self.inflight[key] == identifier else {
                        self.backend?.cancel([identifier]); return
                    }
                    self.inflight.removeValue(forKey: key)
                    self.submitted.remove(identifier)
                    if error != nil {
                        self.retryAfter[key] = self.now().addingTimeInterval(60)
                        self.publish(true, "Notification delivery failed", error: "Notification could not be added. \(ProductIdentity.appName) will retry on a later refresh.")
                        return
                    }
                    self.ledger.recordDelivered(key)
                    do { try self.ledgerStore?.save(self.ledger); self.publish(true, "Notifications authorized") }
                    catch { self.publish(true, "Notification delivered", error: "Notification delivered, but private deduplication history could not be saved. Restart may repeat it.") }
                }
            }
        }
    }
    private func publish(_ enabled: Bool, _ message: String, error: String? = nil) {
        current = Status(enabled: enabled, message: message, error: error)
        let value = current
        gate.lock(); statusRevision &+= 1; let revision = statusRevision; gate.unlock()
        dispatchCurrent { [weak self] in
            guard let self else { return }
            self.gate.lock(); defer { self.gate.unlock() }
            guard revision == self.statusRevision else { return }
            self.onStatus(value)
        }
    }
    private func deliverClick(_ identity: SessionIdentity) { dispatchCurrent { [weak self] in self?.onNavigate(identity) } }
    private func dispatchCurrent(_ body: @escaping () -> Void) {
        gate.lock(); let token = lifecycle; gate.unlock()
        callbackQueue.async { [weak self] in
            guard let self else { return }
            self.gate.lock(); defer { self.gate.unlock() }
            guard self.lifecycle == token, !self.stopped else { return }
            body()
        }
    }
}
