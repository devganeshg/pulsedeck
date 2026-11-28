import AppKit
import Carbon
import PulseDeckCore
import PulseDeckMac

private final class CarbonProbe {
    var operations: [String] = []
    var press: ((UInt32) -> Void)?
    var reject = false
    var rejectHandler = false
    var shortcuts: [Shortcut] = []
    var ids: [UInt32] = []
    var calls: GlobalHotKey.CarbonCalls {
        .init(install: { [self] callback in
            operations.append("install")
            if rejectHandler { throw TestFailure(description: "handler denied") }
            press = callback
            return { [self] in operations.append("remove"); press = nil }
        }, register: { [self] shortcut, id in
            operations.append("register:\(id)")
            if reject { throw TestFailure(description: "collision") }
            shortcuts.append(shortcut); ids.append(id)
            return { [self] in operations.append("unregister:\(id)") }
        })
    }
}

func testGlobalHotKeyDefaultAndMainDelivery() throws {
    try MainActor.assumeIsolated {
        let probe = CarbonProbe()
        var presses = 0
        let hotkey = GlobalHotKey(calls: probe.calls) { presses += 1 }
        try expect(hotkey.rebind(Shortcut()), "default registration succeeds")
        try expect(probe.shortcuts == [Shortcut()] && probe.shortcuts[0].keyCode == 46, "Command-Shift-M semantic registration")
        try expect(GlobalHotKey.carbonModifiers(for: Shortcut()) == UInt32(cmdKey | shiftKey), "Carbon flags, not NSEvent raw flags")
        probe.press?(probe.ids[0])
        try expect(presses == 1 && Thread.isMainThread, "registered press is delivered on main")
        hotkey.stop()
        probe.press?(1)
        try expect(presses == 1, "stopped hotkey cannot invoke action")
    }
}

func testGlobalHotKeyBackgroundDeliveryAndExpiredOwner() throws {
    try MainActor.assumeIsolated {
        let probe = CarbonProbe()
        var invokedOnMain = false
        var hotkey: GlobalHotKey? = GlobalHotKey(calls: probe.calls) { invokedOnMain = Thread.isMainThread }
        try expect(hotkey!.rebind(Shortcut()), "registration")
        let callback = probe.press!
        let dispatched = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { callback(1); dispatched.signal() }
        try expect(dispatched.wait(timeout: .now() + 1) == .success, "off-main event enqueued without UI wait")
        let deadline = Date().addingTimeInterval(1)
        while !invokedOnMain && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        try expect(invokedOnMain, "off-main Carbon boundary marshals action to main")
        hotkey = nil
        callback(1) // A stale OS callback only holds a weak owner.
    }
}

func testGlobalHotKeyCollisionPreservesOldAndMenu() throws {
    try MainActor.assumeIsolated {
        let probe = CarbonProbe()
        var presses = 0
        let hotkey = GlobalHotKey(calls: probe.calls) { presses += 1 }
        try expect(hotkey.rebind(Shortcut()), "initial binding")
        probe.reject = true
        try expect(!hotkey.rebind(Shortcut(keyCode: 12)), "collision reported")
        try expect(hotkey.shortcut == Shortcut() && hotkey.error != nil, "old shortcut remains active and error visible")
        try expect(!probe.operations.contains("unregister:1"), "collision cannot unregister old key")
        probe.press?(probe.ids[0])
        try expect(presses == 1, "old key still invokes action")
    }
    try testOverlayVisibilityRecoversClickThrough() // Menu path is independent of Carbon.
}

func testGlobalHotKeyRebindLifecycle() throws {
    try MainActor.assumeIsolated {
        let probe = CarbonProbe()
        var presses = 0
        var hotkey: GlobalHotKey? = GlobalHotKey(calls: probe.calls) { presses += 1 }
        try expect(hotkey!.rebind(Shortcut()), "first binding")
        try expect(hotkey!.rebind(Shortcut()), "same binding is a no-op")
        try expect(hotkey!.rebind(Shortcut(keyCode: 12)), "replacement binding")
        try expect(probe.operations == ["install", "register:1", "register:2", "unregister:1"], "new registration precedes removal; one retained handler")
        probe.press?(1)
        probe.press?(2)
        try expect(presses == 1, "queued old registration cannot invoke new action")
        hotkey?.stop(); hotkey?.stop(); hotkey = nil
        try expect(probe.operations.suffix(2) == ["unregister:2", "remove"], "quit removes key then handler exactly once")
    }
}

func testGlobalHotKeyDeinitAndHandlerFailure() throws {
    try MainActor.assumeIsolated {
        let probe = CarbonProbe()
        weak var released: GlobalHotKey?
        do {
            let hotkey = GlobalHotKey(calls: probe.calls) {}
            released = hotkey
            try expect(hotkey.rebind(Shortcut()), "registration")
        }
        try expect(released == nil && probe.operations.suffix(2) == ["unregister:1", "remove"], "handler must not retain owner; deinit cleans resources")
        probe.rejectHandler = true
        let failed = GlobalHotKey(calls: probe.calls) {}
        try expect(!failed.rebind(Shortcut()) && failed.error != nil && failed.shortcut == nil, "handler failure is visible without registration")
    }
}

func testGlobalHotKeyValidatesBeforeCarbon() throws {
    try MainActor.assumeIsolated {
        let probe = CarbonProbe()
        let hotkey = GlobalHotKey(calls: probe.calls) {}
        let invalid = Shortcut(keyCode: 46, command: false, shift: true)
        try expect(!hotkey.rebind(invalid) && probe.operations.isEmpty, "plain/shift-only typing never registers")
        try expect(!hotkey.rebind(Shortcut(keyCode: 56)), "modifier key is not a shortcut key")
    }
}

func testShortcutSpecialMenuEquivalents() throws {
    try expect(ShortcutPresentation.keyEquivalent(for: 126) == String(UnicodeScalar(NSUpArrowFunctionKey)!), "arrow uses Cocoa special scalar, not its label")
    try expect(ShortcutPresentation.keyEquivalent(for: 122) == String(UnicodeScalar(NSF1FunctionKey)!), "F1 uses Cocoa function-key scalar")
    try expect(ShortcutPresentation.keyEquivalent(for: 36) == "\r", "Return uses menu equivalent")
    try expect(ShortcutPresentation.keyEquivalent(for: 999) == nil, "unknown key has no misleading equivalent")
    try expect(ShortcutPresentation.label(for: Shortcut(keyCode: 126)).contains("Up"), "special key has a readable label without desktop services")
    try expect(ShortcutPresentation.keyEquivalent(for: 46, layoutCharacter: { _ in "m" }) == "m", "layout supplies printable menu equivalent without WindowServer")
    try expect(ShortcutPresentation.keyEquivalent(for: 0, layoutCharacter: { _ in "ab" }) == nil, "multi-character layouts cannot create malformed menu shortcuts")
    try expect(ShortcutPresentation.keyEquivalent(for: 126, layoutCharacter: { _ in "bad" }) == String(UnicodeScalar(NSUpArrowFunctionKey)!), "special key never relies on layout characters")
    try expect(ShortcutPresentation.modifiers(for: Shortcut()) == [.command, .shift], "menu maps semantic modifiers")
}

func testLoginItemExplicitToggleAndActualStatus() throws {
    try MainActor.assumeIsolated {
        var registrations = 0
        var removals = 0
        var actual = LoginItemService.Status.notRegistered
        let service = LoginItemService(status: { actual }, register: {
            registrations += 1; actual = .requiresApproval
        }, unregister: { removals += 1; actual = .notRegistered })
        try expect(registrations == 0 && removals == 0 && service.status == .notRegistered, "initialization never touches registration")
        service.setEnabled(true)
        try expect(registrations == 1 && service.status == .requiresApproval && service.isEnabled, "approval required is not falsely enabled")
        service.refresh()
        try expect(registrations == 1, "status refresh never registers")
        service.setEnabled(false)
        try expect(removals == 1 && service.status == .notRegistered && !service.isEnabled, "explicit off reflects OS status")
    }
}

func testLoginItemFailureReflectsActualStatus() throws {
    try MainActor.assumeIsolated {
        let service = LoginItemService(status: { .notRegistered }, register: {
            throw TestFailure(description: "not a signed app bundle")
        }, unregister: {})
        service.setEnabled(true)
        try expect(!service.isEnabled && service.error != nil && service.status == .notRegistered, "error never fakes enabled state")
    }
}
