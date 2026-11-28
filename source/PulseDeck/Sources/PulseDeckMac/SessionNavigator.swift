import Foundation
import AppKit
import ApplicationServices
import PulseDeckCore

public struct NavigationApplication {
    public let pid: Int32
    public let bundleID: String
    public init(pid: Int32, bundleID: String) { self.pid = pid; self.bundleID = bundleID }
}
public protocol SessionNavigationBackend: AnyObject {
    func runningApplications() -> [NavigationApplication]
    func activate(_ application: NavigationApplication) -> Bool
    func accessibilityTrusted() -> Bool
    func requestAccessibility()
    func windows(for application: NavigationApplication) -> [NavigationPlan.WindowEvidence]
    func raiseWindow(_ id: Int, application: NavigationApplication) -> Bool
    func resumeInTerminal(command: String) throws
}

public final class SessionNavigator {
    public struct Result {
        public let hostActivated: Bool
        public let workspaceFocused: Bool
        public let needsAccessibility: Bool
        public let notice: String
        public var needsRecovery: Bool { !hostActivated && !workspaceFocused }
    }
    private let backend: SessionNavigationBackend
    private let worker = DispatchQueue(label: "PulseDeck.navigation")
    private let callbackQueue: DispatchQueue
    private let gate = NSRecursiveLock()
    private var generation: UInt64 = 0
    public init(backend: SessionNavigationBackend? = nil, callbackQueue: DispatchQueue = .main) {
        self.backend = backend ?? SystemSessionNavigationBackend(); self.callbackQueue = callbackQueue
    }
    public func stop() { gate.lock(); generation &+= 1; gate.unlock() }
    public func navigate(_ record: SessionRecord, completion: @escaping (Result) -> Void) {
        gate.lock(); generation &+= 1; let token = generation; gate.unlock()
        worker.async { [weak self] in
            guard let self, self.isCurrent(token) else { return }
            let apps = self.backend.runningApplications()
            let bundles: [String]
            switch record.host {
            case .terminal: bundles = ["com.apple.Terminal"]
            case .iTerm2: bundles = ["com.googlecode.iterm2"]
            case .visualStudioCode, nil: bundles = ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.apple.Terminal", "com.googlecode.iterm2"]
            }
            guard let app = bundles.compactMap({ bundle in apps.first { $0.bundleID == bundle } }).first else {
                self.deliver(.init(hostActivated: false, workspaceFocused: false, needsAccessibility: false,
                    notice: "No supported host is running. Nothing was opened or executed. Use an explicit recovery action."), token: token, completion: completion)
                return
            }
            let activated = self.backend.activate(app)
            guard app.bundleID == "com.microsoft.VSCode" || app.bundleID == "com.microsoft.VSCodeInsiders" else {
                self.deliver(.init(hostActivated: activated, workspaceFocused: false, needsAccessibility: false,
                    notice: activated ? "Host activation accepted. Terminal tab and conversation could not be verified; no session was selected." : "Host activation failed. No session was selected."), token: token, completion: completion)
                return
            }
            let activationNotice = activated ? "VS Code activation accepted." : "VS Code activation failed."
            guard self.backend.accessibilityTrusted() else {
                self.deliver(.init(hostActivated: activated, workspaceFocused: false, needsAccessibility: true,
                    notice: "\(activationNotice) Inspecting existing windows needs Accessibility access. Grant only if you want workspace matching; copy and resume actions work without it. No conversation was selected."), token: token, completion: completion)
                return
            }
            let evidence = self.backend.windows(for: app)
            let match = NavigationPlan.workspaceWindow(for: record, windows: evidence)
            let focused = match.map { self.backend.raiseWindow($0, application: app) } ?? false
            let workspaceNotice = match == nil ? "No unique exact workspace window was verified." : "The exact workspace window could not be raised."
            self.deliver(.init(hostActivated: activated || focused, workspaceFocused: focused, needsAccessibility: false,
                notice: focused ? "Workspace focused. Integrated terminal and extension conversation were not selected; exact conversation focus is not verified."
                                : "\(activationNotice) \(workspaceNotice) No workspace was replaced and no conversation was selected."), token: token, completion: completion)
        }
    }
    /// Call only from the explained Grant button, never from launch or normal navigation.
    public func grantAccessibility() { backend.requestAccessibility() }
    /// Only the explicit Resume button calls this; validation precedes any Apple Event.
    public func resumeInTerminal(_ record: SessionRecord, completion: @escaping (String?) -> Void) {
        gate.lock(); let token = generation; gate.unlock()
        worker.async { [weak self] in
            guard let self, self.isCurrent(token) else { return }
            let failure: String?
            do {
                let command = try NavigationPlan.resumeCommand(for: record)
                guard self.isCurrent(token) else { return }
                try self.backend.resumeInTerminal(command: command)
                failure = nil
            }
            catch is NavigationPlan.Failure { failure = "Resume refused: session ID or project path is invalid. No command was executed." }
            catch { failure = "Terminal could not execute the resume command. Automation may be denied or Terminal unavailable; no permission bypass was attempted." }
            self.callbackQueue.async { [weak self] in
                guard let self else { return }
                self.gate.lock(); defer { self.gate.unlock() }
                guard self.generation == token else { return }
                completion(failure)
            }
        }
    }
    private func isCurrent(_ token: UInt64) -> Bool { gate.lock(); defer { gate.unlock() }; return token == generation }
    private func deliver(_ result: Result, token: UInt64, completion: @escaping (Result) -> Void) {
        callbackQueue.async { [weak self] in
            guard let self else { return }
            self.gate.lock(); defer { self.gate.unlock() }
            guard self.generation == token else { return }
            completion(result)
        }
    }
}

/// Runs only on the navigation worker after an explicit Resume action. Child output is never retained.
final class AppleScriptRunner {
    private let executableURL: URL
    private let launch: (Process) throws -> Void

    init(executableURL: URL = URL(fileURLWithPath: "/usr/bin/osascript"),
         launch: @escaping (Process) throws -> Void = { try $0.run() }) {
        self.executableURL = executableURL
        self.launch = launch
    }

    func run(script: String) throws {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try launch(process)
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw POSIXError(.EIO) }
    }
}

private final class SystemSessionNavigationBackend: SessionNavigationBackend {
    private var windowsByID: [Int: AXUIElement] = [:]
    func runningApplications() -> [NavigationApplication] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { NavigationApplication(pid: app.processIdentifier, bundleID: $0) }
        }
    }
    func activate(_ application: NavigationApplication) -> Bool {
        NSRunningApplication(processIdentifier: application.pid)?.activate(options: [.activateIgnoringOtherApps]) ?? false
    }
    func accessibilityTrusted() -> Bool { AXIsProcessTrusted() }
    func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    func windows(for application: NavigationApplication) -> [NavigationPlan.WindowEvidence] {
        windowsByID.removeAll()
        let element = AXUIElementCreateApplication(application.pid)
        AXUIElementSetMessagingTimeout(element, 0.3)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return [] }
        return windows.prefix(64).enumerated().map { index, window in
            AXUIElementSetMessagingTimeout(window, 0.2)
            windowsByID[index] = window
            return .init(id: index, document: attribute(kAXDocumentAttribute, window: window), title: attribute(kAXTitleAttribute, window: window))
        }
    }
    func raiseWindow(_ id: Int, application: NavigationApplication) -> Bool {
        guard let window = windowsByID[id] else { return false }
        let raised = AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
        return raised && activate(application)
    }
    private func attribute(_ name: String, window: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, name as CFString, &value) == .success else { return nil }
        return value as? String
    }
    func resumeInTerminal(command: String) throws {
        let source = "tell application \"Terminal\"\nactivate\ndo script \(NavigationPlan.appleScriptString(command))\nend tell"
        try AppleScriptRunner().run(script: source)
    }
}
