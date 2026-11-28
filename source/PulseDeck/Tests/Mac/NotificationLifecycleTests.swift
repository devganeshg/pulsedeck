import Foundation
import Dispatch
import PulseDeckCore
@testable import PulseDeckMac

func testNotificationsQueuedStatusCannotUndoDisable() throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend(), queue = DispatchQueue(label: "fixture.notification.queued")
        var values: [NotificationService.Status] = []
        let service = NotificationService(directory: directory, callbackQueue: queue, backend: { backend }, onStatus: { values.append($0) })
        queue.suspend()
        service.restore(enabled: true); service.flush()
        service.setEnabled(false); service.flush()
        queue.resume(); queue.sync {}
        try expect(values.allSatisfy { !$0.enabled }, "Queued old authorization status cannot turn preference back on")
        service.stop(); service.flush()
    }
}

func testNotificationsReenableCoalescesOutstandingPermissionRequest() throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend(); backend.authorization = .notDetermined
        let service = NotificationService(directory: directory, backend: { backend })
        defer { service.stop(); service.flush() }
        service.setEnabled(true); service.flush()
        service.setEnabled(false); service.flush()
        service.setEnabled(true); service.flush()
        try expect(backend.requests == 1, "Off/on while authorization is pending never duplicates request")
        backend.authorizationCallbacks[0](true, nil); service.flush()
        try expect(service.status.enabled, "Latest explicit on can consume the one outstanding authorization result")
    }
}

func testNotificationsLongLivedActiveWaitNeverRepeats() throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend(), now = Date()
        let record = integrationRecord(at: now.addingTimeInterval(-8 * 86400).timeIntervalSince1970)
        let service = NotificationService(directory: directory, backend: { backend }, now: { now })
        defer { service.stop(); service.flush() }
        service.restore(enabled: true); service.process([record]); service.flush()
        backend.additions[0].1(nil); service.flush()
        service.process([record]); service.flush()
        try expect(backend.additions.count == 1, "Old but active wait is not re-notified by timestamp pruning")
    }
}

func testNotificationsConcurrentSuccessCallbacksAndObsoleteWait() throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend()
        let service = NotificationService(directory: directory, backend: { backend })
        defer { service.stop(); service.flush() }
        let record = integrationRecord(at: Date().timeIntervalSince1970)
        service.restore(enabled: true); service.process([record]); service.flush()
        let completion = backend.additions[0].1
        DispatchQueue.concurrentPerform(iterations: 40) { _ in completion(nil) }
        service.flush(); service.process([record]); service.flush()
        try expect(backend.additions.count == 1, "Concurrent repeated success callbacks neither duplicate nor corrupt ledger")
        let next = integrationRecord(at: record.stateChangedAt.timeIntervalSince1970 + 1)
        service.process([next]); service.flush()
        service.process([integrationRecord(state: .running)]); service.flush()
        backend.additions[1].1(nil); service.flush()
        let ledger = try NotificationDeliveryStore(directory: directory).load()
        try expect(ledger.shouldDeliver(next), "An obsolete waiting callback cannot record a delivered transition")
        try expect(backend.cancellations.contains(backend.additions[1].0.identifier), "Running explicitly cancels obsolete request")
    }
}

func testNotificationsUnavailableAndCorruptHistoryAreHonest() throws {
    try withSessionDirectory { directory in
        let service = NotificationService(directory: directory, backend: { nil })
        defer { service.stop(); service.flush() }
        service.restore(enabled: true); service.flush()
        try expect(!service.status.enabled && service.status.error != nil, "Missing backend is unavailable, not an enabled silent zero")
        let path = directory.appendingPathComponent("notifications.private.json")
        try Data("broken".utf8).write(to: path)
        let backend = FakeNotificationBackend(), second = NotificationService(directory: directory, backend: { backend })
        defer { second.stop(); second.flush() }
        second.restore(enabled: true); second.process([integrationRecord()]); second.flush()
        try expect(!second.status.enabled && second.status.error != nil && backend.additions.isEmpty, "Corrupt ledger cannot silently discard dedup history")
        try expectStore(try Data(contentsOf: path) == Data("broken".utf8), "Corrupt history is not overwritten")
        try expect(SystemNotificationBackend.makeIfBundled() == nil, "Unbundled CLI never creates the real notification center")
    }
}

func testCoordinatorCorruptStoreRemainsHonestAndUnmodified() throws {
    try withSessionDirectory { directory in
        _ = try SessionStore(directory: directory)
        let path = directory.appendingPathComponent("sessions.json"), bytes = Data("invalid".utf8)
        try bytes.write(to: path)
        let queue = DispatchQueue(label: "fixture.corrupt.publish"), signal = DispatchSemaphore(value: 0)
        var snapshot: MacSessionCoordinator.Snapshot?
        let coordinator = MacSessionCoordinator(directory: directory, callbackQueue: queue) { snapshot = $0; signal.signal() }
        coordinator.start(); defer { coordinator.stop() }
        try expect(signal.wait(timeout: .now() + 2) == .success, "Corruption reported")
        queue.sync {}
        try expect(snapshot?.records == nil && snapshot?.error != nil, "Corrupt store is not represented as a successful empty list")
        try expectStore(try Data(contentsOf: path) == bytes, "App refresh does not silently erase corrupt evidence")
    }
}

func testCoordinatorQueuedPublicationInvalidatedByStop() throws {
    let queue = DispatchQueue(label: "fixture.coordinator.suspended"), entered = DispatchSemaphore(value: 0)
    var count = 0
    queue.suspend()
    let coordinator = MacSessionCoordinator(callbackQueue: queue, refresh: { _ in entered.signal(); return [] }, onUpdate: { _ in count += 1 })
    coordinator.start()
    try expect(entered.wait(timeout: .now() + 2) == .success, "Refresh completed with publication queue suspended")
    coordinator.stop(); queue.resume(); queue.sync {}
    try expect(count == 0, "Stop checks generation at final UI delivery")
}

func testNotificationsCapacityDoesNotRepeatEvictedActiveWaits() throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend()
        let service = NotificationService(directory: directory, backend: { backend })
        defer { service.stop(); service.flush() }
        let at = Date().timeIntervalSince1970
        let records = (0..<513).map { integrationRecord("capacity-\($0)", at: at) }
        service.restore(enabled: true); service.process(records); service.flush()
        for addition in backend.additions { addition.1(nil) }
        service.flush()
        let initialCount = backend.additions.count
        service.process(records); service.flush()
        try expect(backend.additions.count == initialCount, "Capacity handling must not evict an active delivery and re-notify it forever")
        try expect(backend.additions.count <= 512 && service.status.error != nil, "Bound reached is surfaced instead of unbounded state or silent duplication")
    }
}

func testNotificationsStoreFailureSuspendsStaleDeliveryWithoutForgettingHistory() throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend()
        let service = NotificationService(directory: directory, backend: { backend })
        defer { service.stop(); service.flush() }
        let record = integrationRecord(at: Date().timeIntervalSince1970)
        service.restore(enabled: true); service.process([record]); service.flush()
        service.storeUnavailable(); service.flush()
        backend.additions[0].1(nil); service.flush()
        service.setEnabled(false); service.setEnabled(true); service.flush()
        try expect(backend.additions.count == 1, "Permission toggles cannot send stale records while current store read has failed")
        service.process([record]); service.flush()
        try expect(backend.additions.count == 2, "Fresh store snapshot restores delivery")
        backend.additions[1].1(nil); service.flush()
        service.storeUnavailable(); service.flush()
        let ledger = try NotificationDeliveryStore(directory: directory).load()
        try expect(!ledger.shouldDeliver(record), "Store failure is not an authoritative empty snapshot and cannot erase history")
    }
}

func testNotificationsStopSuppressesQueuedStatusAndClicks() throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend(), queue = DispatchQueue(label: "fixture.notification.stop")
        var statuses = 0, clicks = 0
        let service = NotificationService(directory: directory, callbackQueue: queue, backend: { backend }, onStatus: { _ in statuses += 1 }, onNavigate: { _ in clicks += 1 })
        queue.suspend()
        service.restore(enabled: true); service.flush()
        backend.onResponse?(SessionIdentity(sessionID: "s"))
        service.stop(); service.flush()
        queue.resume(); queue.sync {}
        try expect(statuses == 0 && clicks == 0, "Stop invalidates queued UI and notification delegate callbacks")
    }
}
