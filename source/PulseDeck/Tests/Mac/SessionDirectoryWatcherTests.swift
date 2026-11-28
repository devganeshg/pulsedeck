import Foundation
import Dispatch
import Darwin
@testable import PulseDeckMac

private func atomicFixture(_ directory: URL, _ value: String) throws {
    let temporary = directory.appendingPathComponent("swap-\(UUID().uuidString)")
    try Data(value.utf8).write(to: temporary)
    guard rename(temporary.path, directory.appendingPathComponent("sessions.json").path) == 0 else {
        throw TestFailure(description: "Fixture rename failed")
    }
}

private func settleWatcher(_ watcher: SessionDirectoryWatcher, queue: DispatchQueue, signal: DispatchSemaphore) throws {
    watcher.start()
    try expect(signal.wait(timeout: .now() + 2) == .success, "initial reload delivered")
    queue.sync {}
}

func testWatcherRefreshDoesNotSelfRepeat() throws {
    try withSessionDirectory { directory in
        let store = try SessionStore(directory: directory)
        let at = Date(timeIntervalSince1970: 1_000)
        try store.update(sessionEvent("seed"), at: at)
        let signal = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "fixture.watcher.refresh")
        var callbackError: Error?
        let watcher = SessionDirectoryWatcher(directory: directory, callbackQueue: queue) {
            do { try store.refresh(at: at) }
            catch { callbackError = error }
            signal.signal()
        }
        defer { watcher.stop() }
        try settleWatcher(watcher, queue: queue, signal: signal)
        try expect(signal.wait(timeout: .now() + 0.4) == .timedOut, "initial no-op refresh does not feed back into watcher")
        try store.update(sessionEvent("external"), at: at)
        try expect(signal.wait(timeout: .now() + 2) == .success, "external state replacement triggers refresh")
        try expect(signal.wait(timeout: .now() + 0.4) == .timedOut, "watcher-triggered no-op refresh does not self-repeat")
        queue.sync {}
        try expect(callbackError == nil, "watcher refresh succeeds")
        try expectStore(try store.read().map(\.sessionID) == ["external", "seed"], "external update remains visible")
    }
}

func testWatcherAtomicRenameAndDebounce() throws {
    try withSessionDirectory { directory in
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let signal = DispatchSemaphore(value: 0)
        let callbackQueue = DispatchQueue(label: "fixture.watcher.delivery")
        let key = DispatchSpecificKey<Int>(); callbackQueue.setSpecific(key: key, value: 1)
        var correctQueue = true
        let watcher = SessionDirectoryWatcher(directory: directory, callbackQueue: callbackQueue) {
            correctQueue = correctQueue && DispatchQueue.getSpecific(key: key) == 1
            signal.signal()
        }
        defer { watcher.stop() }
        try settleWatcher(watcher, queue: callbackQueue, signal: signal)
        for index in 0..<20 { try atomicFixture(directory, "{\"value\":\(index)}") }
        try expect(signal.wait(timeout: .now() + 2) == .success, "directory watcher observes replaced state inode")
        try expect(signal.wait(timeout: .now() + 0.25) == .timedOut, "100ms debounce coalesces burst")
        callbackQueue.sync { }
        try expect(correctQueue, "callbacks on requested queue")
        try atomicFixture(directory, "second")
        try expect(signal.wait(timeout: .now() + 2) == .success, "watch continues after replacement")
    }
}

func testWatcherStopSuppressesQueuedCallbacksAndRestarts() throws {
    try withSessionDirectory { directory in
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let signal = DispatchSemaphore(value: 0)
        let blocked = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "fixture.watcher.blocked")
        let watcher = SessionDirectoryWatcher(directory: directory, callbackQueue: queue) { signal.signal() }
        try settleWatcher(watcher, queue: queue, signal: signal)
        queue.async { entered.signal(); _ = blocked.wait(timeout: .now() + 3) }
        try expect(entered.wait(timeout: .now() + 1) == .success, "callback queue blocked")
        try atomicFixture(directory, "queued")
        // Bounded wait lets the real DispatchSource debounce enqueue onto the blocked target.
        try expect(signal.wait(timeout: .now() + 0.25) == .timedOut, "delivery queued behind barrier")
        watcher.pause()
        blocked.signal()
        queue.sync {}
        try expect(signal.wait(timeout: .now() + 0.2) == .timedOut, "pause invalidates queued delivery")
        watcher.start()
        try expect(signal.wait(timeout: .now() + 2) == .success, "restart requests fresh reload")
        watcher.stop()
        try atomicFixture(directory, "stopped")
        try expect(signal.wait(timeout: .now() + 0.3) == .timedOut, "stopped callbacks suppressed")
    }
}

func testWatcherRecreatesDirectoryAndRecoversInitiallyMissing() throws {
    try withSessionDirectory { directory in
        let signal = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "fixture.watcher.recreation")
        let watcher = SessionDirectoryWatcher(directory: directory, callbackQueue: queue) { signal.signal() }
        defer { watcher.stop() }
        try settleWatcher(watcher, queue: queue, signal: signal)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try atomicFixture(directory, "created")
        try expect(signal.wait(timeout: .now() + 2) == .success, "initially missing directory recovered")
        try FileManager.default.removeItem(at: directory)
        try expect(signal.wait(timeout: .now() + 2) == .success, "deletion triggers reload")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try atomicFixture(directory, "recreated")
        try expect(signal.wait(timeout: .now() + 2) == .success, "recreated directory reattached")
        // Drain any overlapping creation event before proving later atomic replacement is observed.
        while signal.wait(timeout: .now() + 0.2) == .success { }
        try atomicFixture(directory, "after-recreation")
        try expect(signal.wait(timeout: .now() + 2) == .success, "reattached source observes later writes")
    }
}

func testWatcherWakeInvalidatesOldGenerationAndReloadsOnce() throws {
    try withSessionDirectory { directory in
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let signal = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "fixture.watcher.wake")
        let watcher = SessionDirectoryWatcher(directory: directory, callbackQueue: queue) { signal.signal() }
        defer { watcher.stop() }
        try settleWatcher(watcher, queue: queue, signal: signal)
        queue.suspend()
        try atomicFixture(directory, "old-generation")
        try expect(signal.wait(timeout: .now() + 0.25) == .timedOut, "old callback enqueued")
        watcher.wake()
        queue.resume()
        try expect(signal.wait(timeout: .now() + 2) == .success, "wake reloads")
        try expect(signal.wait(timeout: .now() + 0.25) == .timedOut, "old generation suppressed; exactly one fresh wake callback")
        watcher.stop(); watcher.wake()
        try expect(signal.wait(timeout: .now() + 0.25) == .timedOut, "wake does not restart paused watcher")
    }
}

func testWatcherDefaultMainQueueAndReentrantStop() throws {
    try withSessionDirectory { directory in
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        var delivered = false
        var onMain = false
        var watcher: SessionDirectoryWatcher?
        watcher = SessionDirectoryWatcher(directory: directory) {
            delivered = true; onMain = Thread.isMainThread
            watcher?.stop()
        }
        watcher?.start()
        let deadline = Date().addingTimeInterval(2)
        while !delivered && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        try expect(delivered && onMain, "main queue default; callback can stop reentrantly")
        watcher = nil
    }
}
