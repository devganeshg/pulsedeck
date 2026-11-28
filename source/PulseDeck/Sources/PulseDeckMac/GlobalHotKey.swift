import AppKit
import Carbon
import PulseDeckCore

/// Main-thread owner of one Carbon registration and one retained event handler.
/// CarbonCalls replaces only the OS boundary; lifecycle/rebind behavior stays real in tests.
@MainActor
public final class GlobalHotKey {
    public struct CarbonCalls {
        public let install: (@escaping (UInt32) -> Void) throws -> (() -> Void)
        public let register: (Shortcut, UInt32) throws -> (() -> Void)
        public init(install: @escaping (@escaping (UInt32) -> Void) throws -> (() -> Void),
                    register: @escaping (Shortcut, UInt32) throws -> (() -> Void)) {
            self.install = install; self.register = register
        }
        public static var live: CarbonCalls {
            CarbonCalls(install: { callback in
                let box = HandlerBox(callback)
                let context = Unmanaged.passRetained(box)
                var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                var handler: EventHandlerRef?
                let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
                    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                    var id = EventHotKeyID()
                    let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                    guard result == noErr, id.signature == signature else { return OSStatus(eventNotHandledErr) }
                    Unmanaged<HandlerBox>.fromOpaque(userData).takeUnretainedValue().callback(id.id)
                    return noErr
                }, 1, &type, context.toOpaque(), &handler)
                guard status == noErr, let handler else {
                    context.release()
                    throw CarbonError(operation: "InstallEventHandler", status: status)
                }
                return { RemoveEventHandler(handler); context.release() }
            }, register: { shortcut, id in
                var reference: EventHotKeyRef?
                let status = RegisterEventHotKey(UInt32(shortcut.keyCode), carbonModifiers(for: shortcut),
                    EventHotKeyID(signature: signature, id: id), GetApplicationEventTarget(), 0, &reference)
                guard status == noErr, let reference else {
                    throw CarbonError(operation: "RegisterEventHotKey", status: status)
                }
                return { UnregisterEventHotKey(reference) }
            })
        }
    }

    public private(set) var shortcut: Shortcut?
    public private(set) var error: String?
    private let calls: CarbonCalls
    private let action: @MainActor () -> Void
    private var removeHandler: (() -> Void)?
    private var unregister: (() -> Void)?
    private var activeID: UInt32?
    private var nextID: UInt32 = 0

    public init(calls: CarbonCalls = .live, action: @escaping @MainActor () -> Void) {
        self.calls = calls; self.action = action
    }

    @discardableResult public func rebind(_ shortcut: Shortcut) -> Bool {
        guard shortcut.isValid else {
            error = "Choose a key with Command, Option, or Control (Shift alone is not enough)."
            return false
        }
        if self.shortcut == shortcut { error = nil; return true }
        do {
            if removeHandler == nil {
                removeHandler = try calls.install { [weak self] id in
                    if Thread.isMainThread {
                        MainActor.assumeIsolated { self?.receive(id) }
                    } else {
                        DispatchQueue.main.async { [weak self] in self?.receive(id) }
                    }
                }
            }
            nextID &+= 1
            let id = nextID
            // Collision failure must leave the previous registration intact.
            let replacement = try calls.register(shortcut, id)
            let previous = unregister
            unregister = replacement; activeID = id; self.shortcut = shortcut
            previous?()
            error = nil
            return true
        } catch {
            self.error = "Shortcut unavailable: \(error.localizedDescription) The previous shortcut and menu remain available."
            return false
        }
    }

    public func stop() {
        activeID = nil; shortcut = nil
        unregister?(); unregister = nil
        removeHandler?(); removeHandler = nil
    }
    private func receive(_ id: UInt32) { if id == activeID { action() } }
    deinit { unregister?(); removeHandler?() }

    public nonisolated static func carbonModifiers(for shortcut: Shortcut) -> UInt32 {
        (shortcut.command ? UInt32(cmdKey) : 0) | (shortcut.shift ? UInt32(shiftKey) : 0) |
        (shortcut.option ? UInt32(optionKey) : 0) | (shortcut.control ? UInt32(controlKey) : 0)
    }
}

private let signature: OSType = 0x464D4F4E // FMON
private final class HandlerBox {
    let callback: (UInt32) -> Void
    init(_ callback: @escaping (UInt32) -> Void) { self.callback = callback }
}
private struct CarbonError: LocalizedError {
    let operation: String
    let status: OSStatus
    var errorDescription: String? { "\(operation) returned OSStatus \(status)." }
}

/// Carbon physical keycodes are not menu-equivalent characters. Translate printable
/// keys using the current layout, and map Cocoa's special-key scalars explicitly.
public enum ShortcutPresentation {
    public static func modifiers(for shortcut: Shortcut) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if shortcut.command { flags.insert(.command) }
        if shortcut.shift { flags.insert(.shift) }
        if shortcut.option { flags.insert(.option) }
        if shortcut.control { flags.insert(.control) }
        return flags
    }

    public static func keyEquivalent(for code: UInt16) -> String? {
        keyEquivalent(for: code, layoutCharacter: layoutCharacter)
    }

    public static func keyEquivalent(for code: UInt16, layoutCharacter: (UInt16) -> String?) -> String? {
        let special: [UInt16: Int] = [
            36: 13, 48: 9, 49: 32, 51: 8, 53: 27, 76: 3,
            114: NSHelpFunctionKey, 115: NSHomeFunctionKey, 116: NSPageUpFunctionKey,
            117: NSDeleteFunctionKey, 119: NSEndFunctionKey, 121: NSPageDownFunctionKey,
            123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey,
            125: NSDownArrowFunctionKey, 126: NSUpArrowFunctionKey
        ]
        if let scalar = special[code].flatMap(UnicodeScalar.init) { return String(scalar) }
        let functions: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        if let index = functions.firstIndex(of: code) {
            return UnicodeScalar(NSF1FunctionKey + index).map(String.init)
        }
        guard Shortcut(keyCode: code).isValid, let text = layoutCharacter(code)?.lowercased(),
              text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar) else { return nil }
        return text
    }

    private static func layoutCharacter(_ code: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, characters.count, &length, &characters)
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).lowercased()
        return text.unicodeScalars.count == 1 ? text : nil
    }

    public static func label(for shortcut: Shortcut) -> String {
        let names: [UInt16: String] = [36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Escape", 76: "Enter",
            114: "Help", 115: "Home", 116: "Page Up", 117: "Forward Delete", 119: "End", 121: "Page Down",
            123: "Left", 124: "Right", 125: "Down", 126: "Up"]
        let equivalent = keyEquivalent(for: shortcut.keyCode)
        let key: String
        if let name = names[shortcut.keyCode] { key = name }
        else if let scalar = equivalent?.unicodeScalars.first,
                Int(scalar.value) >= NSF1FunctionKey && Int(scalar.value) <= NSF20FunctionKey {
            key = "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
        } else { key = equivalent?.uppercased() ?? "Key \(shortcut.keyCode)" }
        return (shortcut.control ? "⌃" : "") + (shortcut.option ? "⌥" : "") +
            (shortcut.shift ? "⇧" : "") + (shortcut.command ? "⌘" : "") + key
    }
}
