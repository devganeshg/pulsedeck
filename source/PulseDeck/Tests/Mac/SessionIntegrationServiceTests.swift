import Foundation
import Dispatch
import Darwin
import PulseDeckCore
@testable import PulseDeckMac

final class FakeNotificationBackend: NotificationBackend {
    var onResponse: ((SessionIdentity) -> Void)?
    var foregroundAllowed: (() -> Bool)?
    var authorization: NotificationAuthorization = .authorized
    var requests = 0
    var statusReads = 0
    var authorizationCallbacks: [(Bool, Error?) -> Void] = []
    var additions: [(SessionNotification, (Error?) -> Void)] = []
    var cancellations: [String] = []
    func status(_ completion: @escaping (NotificationAuthorization) -> Void) { statusReads += 1; completion(authorization) }
    func requestAuthorization(_ completion: @escaping (Bool, Error?) -> Void) { requests += 1; authorizationCallbacks.append(completion) }
    func add(_ notification: SessionNotification, completion: @escaping (Error?) -> Void) { additions.append((notification, completion)) }
    func cancel(_ identifiers: [String]) { cancellations += identifiers }
}

private func notificationFixture(_ body: (URL, FakeNotificationBackend, NotificationService, inout [NotificationService.Status]) throws -> Void) throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend()
        let delivery = DispatchQueue(label: "fixture.notification.status")
        var statuses: [NotificationService.Status] = []
        let service = NotificationService(directory: directory, callbackQueue: delivery, backend: { backend }, onStatus: { statuses.append($0) })
        defer { service.stop(); service.flush(); delivery.sync {} }
        try body(directory, backend, service, &statuses)
    }
}

func testNotificationsLaunchReadOnlyExplicitOptInAndDenied() throws {
    try notificationFixture { _, backend, service, _ in
        backend.authorization = .notDetermined
        service.restore(enabled: true); service.flush()
        try expect(backend.requests == 0 && backend.additions.isEmpty, "Launch only reads authorization; never prompts")
        service.setEnabled(true); service.setEnabled(true); service.flush()
        try expect(backend.requests == 1, "Repeated on toggle coalesces one authorization request")
        backend.authorizationCallbacks[0](false, nil); service.flush()
        try expect(!service.status.enabled && service.status.error != nil, "Denial turns preference off with honest error")
        backend.authorization = .denied
        service.setEnabled(true); service.flush()
        try expect(backend.requests == 1 && !service.status.enabled, "Denied does not automatically reprompt")
    }
}

func testNotificationsSuccessOnlyInflightRestartAndReentry() throws {
    try notificationFixture { directory, backend, service, _ in
        let record = integrationRecord(at: Date().timeIntervalSince1970)
        service.restore(enabled: true); service.process([record]); service.process([record]); service.flush()
        try expect(backend.additions.count == 1, "Inflight requests deduplicate")
        let note = backend.additions[0].0
        try expect(note.title == ProductIdentity.appName && note.body == "project · Waiting for reply", "PulseDeck is the title; only project basename and fixed reason appear in the body")
        try expect(note.identity == record.id, "Minimal compound IDs retained for click")
        let ledger = try NotificationDeliveryStore(directory: directory)
        try expectStore(try ledger.load().keys.isEmpty, "No persistence before success callback")
        backend.additions[0].1(nil); service.flush()
        try expectStore(try !ledger.load().shouldDeliver(record), "Successful callback persisted")
        let secondBackend = FakeNotificationBackend()
        let second = NotificationService(directory: directory, backend: { secondBackend })
        defer { second.stop(); second.flush() }
        second.restore(enabled: true); second.process([record]); second.flush()
        try expect(secondBackend.additions.isEmpty, "Restart suppresses same transition")
        second.process([integrationRecord(at: record.stateChangedAt.timeIntervalSince1970 + 1)]); second.flush()
        try expect(secondBackend.additions.count == 1, "New wait transition not suppressed")
        let permission = integrationRecord("permission-2", cwd: "/private/not-for-notifications/Review Café", state: .waitingForPermission)
        second.process([permission]); second.flush()
        let permissionNote = secondBackend.additions.last?.0
        try expect(permissionNote?.title == ProductIdentity.appName && permissionNote?.body == "Review Café · Permission required",
            "Permission notifications retain Unicode project context without exposing the full path")
        try expect(permissionNote?.identity == permission.id, "Branding never changes the notification navigation identity")
    }
}

func testNotificationsFailureBackoffDisableAndStaleAuthorization() throws {
    try withSessionDirectory { directory in
        let backend = FakeNotificationBackend()
        var now = Date()
        let service = NotificationService(directory: directory, backend: { backend }, now: { now })
        defer { service.stop(); service.flush() }
        let record = integrationRecord(at: now.timeIntervalSince1970)
        service.restore(enabled: true); service.process([record]); service.flush()
        backend.additions[0].1(POSIXError(.EIO)); service.flush()
        service.process([record]); service.flush()
        try expect(backend.additions.count == 1, "Failure is not a busy retry loop")
        now.addTimeInterval(61); service.process([record]); service.flush()
        try expect(backend.additions.count == 2, "Failed add retries on a later refresh")
        service.setEnabled(false); service.flush()
        backend.additions[1].1(nil); service.flush()
        let ledger = try NotificationDeliveryStore(directory: directory)
        try expectStore(try ledger.load().keys.isEmpty, "Disabled inflight callback never records success")
        try expect(backend.cancellations.contains(backend.additions[1].0.identifier), "Disable explicitly cancels old requests")
        backend.authorization = .notDetermined
        service.setEnabled(true); service.flush()
        service.setEnabled(false); service.flush()
        backend.authorizationCallbacks.last?(true, nil); service.flush()
        try expect(!service.status.enabled && backend.additions.count == 2, "Old authorization cannot turn notifications back on")
    }
}

func testNotificationPrivateStoreAtomicPermissionsAndSymlinks() throws {
    try withSessionDirectory { directory in
        let store = try NotificationDeliveryStore(directory: directory)
        var ledger = NotificationDeduper(); ledger.recordDelivered(.init(integrationRecord()))
        try store.save(ledger)
        let path = directory.appendingPathComponent("notifications.private.json")
        var info = stat(); try expect(lstat(path.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "Ledger is private 0600")
        try expectStore(try store.load() == ledger, "Ledger round trip")
        let bytes = try Data(contentsOf: path)
        try expect(!String(decoding: bytes, as: UTF8.self).contains("/one/project"), "No cwd retained in delivery keys")
        try FileManager.default.removeItem(at: path)
        let target = directory.appendingPathComponent("target")
        try Data("secret".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: target)
        do { try store.save(ledger); throw TestFailure(description: "symlink accepted") } catch is TestFailure { throw TestFailure(description: "symlink accepted") } catch { }
        try expectStore(try Data(contentsOf: target) == Data("secret".utf8), "Symlink target untouched")
    }
}

func testSessionCoordinatorOffMainFailureStopAndWake() throws {
    let workerEntered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let delivered = DispatchSemaphore(value: 0)
    let callbacks = DispatchQueue(label: "fixture.session.delivery")
    var calls = 0, onMain = false, values: [MacSessionCoordinator.Snapshot] = []
    let coordinator = MacSessionCoordinator(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString),
        callbackQueue: callbacks, cleanupInterval: 3600, refresh: { _ in
            onMain = Thread.isMainThread; calls += 1
            if calls == 1 { workerEntered.signal(); _ = release.wait(timeout: .now() + 3) }
            return [integrationRecord()]
        }, onUpdate: { values.append($0); delivered.signal() })
    coordinator.start()
    try expect(workerEntered.wait(timeout: .now() + 2) == .success, "Refresh began off-main")
    coordinator.wake(); release.signal()
    try expect(delivered.wait(timeout: .now() + 2) == .success, "Wake publishes fresh generation")
    callbacks.sync {}
    try expect(!onMain && calls >= 2 && values.count == 1, "Wake discards old blocked refresh")
    coordinator.stop()
    try expect(delivered.wait(timeout: .now() + 0.2) == .timedOut, "Stop prevents deliveries")
    let failed = MacSessionCoordinator(callbackQueue: callbacks, refresh: { _ in throw POSIXError(.EACCES) }, onUpdate: { values.append($0); delivered.signal() })
    failed.start(); defer { failed.stop() }
    try expect(delivered.wait(timeout: .now() + 2) == .success, "Errors published instead of false empty")
    callbacks.sync {}
    try expect(values.last?.error != nil && values.last?.records == nil, "Store failure is not a zero-session success")
}
