import AppKit
import Foundation
import PulseDeckCore

/// Retains the watcher; store creation, lock waits, reads and hourly retention are all off-main.
public final class MacSessionCoordinator {
    public struct Snapshot {
        public let records: [SessionRecord]?
        public let error: String?
    }
    private let worker = DispatchQueue(label: "PulseDeck.session-store")
    private let callbacks: DispatchQueue
    private let gate = NSRecursiveLock()
    private let refresh: (Date) throws -> [SessionRecord]
    private let directory: URL
    private let cleanupInterval: TimeInterval
    private let onUpdate: (Snapshot) -> Void
    private var active = false
    private var generation: UInt64 = 0
    private var watcher: SessionDirectoryWatcher?
    private var timer: DispatchSourceTimer?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?

    public init(directory: URL = SessionStore.defaultDirectory, callbackQueue: DispatchQueue = .main,
                cleanupInterval: TimeInterval = 3600, refresh: ((Date) throws -> [SessionRecord])? = nil,
                onUpdate: @escaping (Snapshot) -> Void) {
        self.directory = directory; callbacks = DispatchQueue(label: "PulseDeck.session-publication", target: callbackQueue)
        self.cleanupInterval = max(0.05, cleanupInterval); self.onUpdate = onUpdate
        // Deliberately use a read first: a corrupt/unsafe store becomes an honest UI error,
        // rather than being silently recovered into a false "No sessions waiting" snapshot.
        self.refresh = refresh ?? { at in
            let store = try SessionStore(directory: directory)
            _ = try store.read()
            return try store.refresh(at: at)
        }
    }
    public func start() {
        gate.lock(); defer { gate.unlock() }
        guard !active else { return }
        active = true; generation &+= 1
        let watcher = SessionDirectoryWatcher(directory: directory, callbackQueue: worker) { [weak self] in self?.reload() }
        self.watcher = watcher; watcher.start()
        let center = NSWorkspace.shared.notificationCenter
        wakeObserver = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in self?.wake() }
        sleepObserver = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in self?.invalidate() }
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in self?.wake() }
        let timer = DispatchSource.makeTimerSource(queue: worker)
        timer.schedule(deadline: .now() + self.cleanupInterval, repeating: self.cleanupInterval, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.reload() }
        self.timer = timer; timer.resume()
        reload()
    }
    public func stop() {
        gate.lock(); active = false; generation &+= 1
        let watcher = self.watcher; self.watcher = nil
        timer?.cancel(); timer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        wakeObserver = nil; sleepObserver = nil; activationObserver = nil
        gate.unlock()
        // Never hold the coordinator gate while waiting for a watcher callback that takes it.
        watcher?.stop()
    }
    public func wake() { invalidate(); reload() }
    /// Off-main, under the store lock; the directory watcher then reloads the card.
    public func clearWaiting(_ shown: [SessionRecord], completion: @escaping (Int?) -> Void) {
        let directory = self.directory
        worker.async { [weak self] in
            let removed = try? SessionStore(directory: directory).clearWaiting(matching: shown, at: Date())
            self?.callbacks.async { completion(removed) }
            self?.reload()
        }
    }
    public func reload() {
        gate.lock(); let token = generation; let live = active; gate.unlock()
        guard live else { return }
        worker.async { [weak self] in
            guard let self, self.isCurrent(token) else { return }
            let result: Snapshot
            do { result = Snapshot(records: try self.refresh(Date()), error: nil) }
            catch { result = Snapshot(records: nil, error: "Claude session store could not be read. Waiting count is unknown; check file permissions or repair the store.") }
            self.callbacks.async { [weak self] in
                guard let self else { return }
                self.gate.lock(); defer { self.gate.unlock() }
                guard self.active, self.generation == token else { return }
                self.onUpdate(result)
            }
        }
    }
    private func invalidate() { gate.lock(); if active { generation &+= 1 }; gate.unlock() }
    private func isCurrent(_ token: UInt64) -> Bool {
        gate.lock(); defer { gate.unlock() }; return active && generation == token
    }
    deinit { stop() }
}
