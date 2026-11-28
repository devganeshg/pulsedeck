import Foundation
import Dispatch
import Darwin
import AppKit

/// Watches the directory, not the atomically replaced JSON inode. The callback is a reload
/// signal; callers can read/refresh off-main and publish their resulting snapshot separately.
public final class SessionDirectoryWatcher {
    private let directory: URL
    private let callbackQueue: DispatchQueue
    private let callback: () -> Void
    private let queue = DispatchQueue(label: "PulseDeck.session-directory")
    // Recursive so callbacks may stop/restart. Held through delivery: once stop returns,
    // neither a queued old-generation callback nor an in-flight callback can begin.
    private let gate = NSRecursiveLock()
    private var active = false
    private var generation: UInt64 = 0
    private var debounceID: UInt64 = 0
    private var source: DispatchSourceFileSystemObject?
    private var retry: DispatchSourceTimer?
    private var pending: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?

    public init(directory: URL = SessionStore.defaultDirectory,
                callbackQueue: DispatchQueue = .main, onChange: @escaping () -> Void) {
        self.directory = directory
        self.callbackQueue = callbackQueue
        callback = onChange
    }

    public func start() {
        gate.lock(); defer { gate.unlock() }
        guard !active else { return }
        active = true
        generation &+= 1
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in self?.wake() }
        connect()
        scheduleReload()
    }

    public func pause() { stop() }

    public func stop() {
        gate.lock(); defer { gate.unlock() }
        active = false
        generation &+= 1
        cancelSources()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    public func wake() {
        gate.lock(); defer { gate.unlock() }
        guard active else { return }
        generation &+= 1
        cancelSources()
        connect()
        scheduleReload()
    }

    deinit { stop() }

    private func cancelSources() {
        pending?.cancel(); pending = nil
        source?.cancel(); source = nil
        retry?.cancel(); retry = nil
    }

    private func connect() {
        guard active, source == nil else { return }
        let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd >= 0 {
            retry?.cancel(); retry = nil
            let token = generation
            let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .revoke], queue: queue)
            watch.setCancelHandler { close(fd) }
            watch.setEventHandler { [weak self, weak watch] in
                guard let self, let watch else { return }
                self.gate.lock(); defer { self.gate.unlock() }
                guard self.active, self.generation == token else { return }
                let flags = watch.data
                if !flags.intersection([.rename, .delete, .revoke]).isEmpty {
                    self.source?.cancel(); self.source = nil
                    self.connect()
                }
                self.scheduleReload()
            }
            source = watch
            watch.resume()
        } else if retry == nil {
            // No polling when present. While missing, retry every 250ms until reattached.
            let token = generation
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.gate.lock(); defer { self.gate.unlock() }
                guard self.active, self.generation == token else { return }
                self.connect()
                if self.source != nil { self.scheduleReload() }
            }
            retry = timer
            timer.resume()
        }
    }

    private func scheduleReload() {
        pending?.cancel()
        debounceID &+= 1
        let ticket = debounceID
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.gate.lock(); defer { self.gate.unlock() }
            guard self.active, self.generation == token, self.debounceID == ticket else { return }
            self.pending = nil
            self.callbackQueue.async { [weak self] in
                guard let self else { return }
                self.gate.lock(); defer { self.gate.unlock() }
                // Check at delivery, not only when the coordinator enqueued the callback.
                guard self.active, self.generation == token else { return }
                self.callback()
            }
        }
        pending = work
        queue.asyncAfter(deadline: .now() + .milliseconds(100), execute: work)
    }
}
