import Foundation
import Dispatch
import PulseDeckCore
@testable import PulseDeckMac

final class FakeNavigationBackend: SessionNavigationBackend {
    var applications: [NavigationApplication] = []
    var trusted = false
    var prompts = 0
    var activated: [Int32] = []
    var windowsRead: [Int32] = []
    var raised: [Int] = []
    var commands: [String] = []
    var evidence: [NavigationPlan.WindowEvidence] = []
    var activationSuccess = true
    var raiseSucceeds = true
    var resumeError: Error?
    var onResume: ((String) throws -> Void)?
    var resumeOnMain: [Bool] = []
    var onRunningApplications: (() -> Void)?
    func runningApplications() -> [NavigationApplication] { onRunningApplications?(); return applications }
    func activate(_ application: NavigationApplication) -> Bool { activated.append(application.pid); return activationSuccess }
    func accessibilityTrusted() -> Bool { trusted }
    func requestAccessibility() { prompts += 1 }
    func windows(for application: NavigationApplication) -> [NavigationPlan.WindowEvidence] { windowsRead.append(application.pid); return evidence }
    func raiseWindow(_ id: Int, application: NavigationApplication) -> Bool { raised.append(id); return raiseSucceeds }
    func resumeInTerminal(command: String) throws {
        resumeOnMain.append(Thread.isMainThread)
        commands.append(command)
        try onResume?(command)
        if let resumeError { throw resumeError }
    }
}

private func navigationResult(_ backend: FakeNavigationBackend, record: SessionRecord = integrationRecord()) throws -> SessionNavigator.Result {
    let callbacks = DispatchQueue(label: "fixture.navigator.fallback"), signal = DispatchSemaphore(value: 0)
    let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
    var result: SessionNavigator.Result?
    navigator.navigate(record) { result = $0; signal.signal() }
    try expect(signal.wait(timeout: .now() + 2) == .success, "Navigation completes without interacting with real applications")
    callbacks.sync {}
    try expect(backend.commands.isEmpty && backend.prompts == 0, "Normal navigation never resumes or prompts")
    guard let result else { throw TestFailure(description: "Navigation did not publish a result") }
    return result
}

private func vscodeBackend(trusted: Bool = true) -> FakeNavigationBackend {
    let backend = FakeNavigationBackend()
    backend.applications = [.init(pid: 2, bundleID: "com.microsoft.VSCode")]
    backend.trusted = trusted
    return backend
}

func testNavigatorAbsentHostNeedsRecovery() throws {
    let backend = FakeNavigationBackend()
    let result = try navigationResult(backend)
    try expect(!result.hostActivated && !result.workspaceFocused && result.needsRecovery, "Absent host needs explicit recovery, not a focus success")
    try expect(!result.workspaceFocused && !result.needsAccessibility && result.notice.contains("No supported host"), "Absent host is reported honestly")
    try expect(backend.activated.isEmpty && backend.windowsRead.isEmpty && backend.raised.isEmpty, "Absent host performs no activation or AX work")
}

func testNavigatorAcceptedActivationWithoutAccessibility() throws {
    let backend = vscodeBackend(trusted: false)
    let result = try navigationResult(backend)
    try expect(result.hostActivated && !result.workspaceFocused && !result.needsRecovery, "Accepted host activation is enough to suppress automatic recovery")
    try expect(result.notice.contains("activation accepted"), "Accepted activation must not be described merely as attempted")
    try expect(!result.workspaceFocused && result.needsAccessibility && backend.windowsRead.isEmpty, "AX denial preserves host-only fallback without inspecting windows")
}

func testNavigatorAcceptedActivationWithoutMatch() throws {
    let backend = vscodeBackend()
    backend.evidence = [.init(id: 3, document: "/other/project", title: "project")]
    let result = try navigationResult(backend)
    try expect(result.hostActivated && !result.workspaceFocused && !result.needsRecovery, "Accepted host activation is enough to suppress automatic recovery")
    try expect(result.notice.contains("activation accepted"), "No exact workspace match must retain accepted host activation")
    try expect(!result.workspaceFocused && backend.raised.isEmpty, "Same basename is not sufficient to raise a window")
}

func testNavigatorAcceptedActivationWithAmbiguousMatch() throws {
    let backend = vscodeBackend()
    backend.evidence = [.init(id: 3, document: "/one/project", title: "project"), .init(id: 4, document: "file:///one/project", title: "project")]
    let result = try navigationResult(backend)
    try expect(result.hostActivated && !result.workspaceFocused && !result.needsRecovery, "Accepted host activation is enough to suppress automatic recovery")
    try expect(result.notice.contains("activation accepted"), "Ambiguous workspace evidence must retain accepted host activation")
    try expect(!result.workspaceFocused && backend.raised.isEmpty, "Ambiguous evidence never raises an arbitrary window")
}

func testNavigatorAcceptedActivationWithFailedRaise() throws {
    let backend = vscodeBackend(); backend.raiseSucceeds = false
    backend.evidence = [.init(id: 3, document: "/one/project", title: "project")]
    let result = try navigationResult(backend)
    try expect(result.hostActivated && !result.workspaceFocused && !result.needsRecovery, "Failed exact raise does not undo accepted host activation")
    try expect(result.notice.contains("activation accepted") && result.notice.contains("could not be raised"), "Failed exact raise preserves accepted activation and explains the failure")
    try expect(!result.workspaceFocused && backend.raised == [3], "Failed exact raise is not workspace focus")
}

func testNavigatorFailedActivationAndRaiseNeedRecovery() throws {
    let backend = vscodeBackend(); backend.activationSuccess = false; backend.raiseSucceeds = false
    backend.evidence = [.init(id: 3, document: "/one/project", title: "project")]
    let result = try navigationResult(backend)
    try expect(!result.hostActivated && !result.workspaceFocused && result.needsRecovery, "Failed activation without exact focus requires recovery")
    try expect(result.notice.contains("activation failed") && !result.workspaceFocused && backend.raised == [3], "Both failures must not claim host or workspace focus")
}

func testNavigatorFailedActivationWithoutAccessibilityNeedsRecovery() throws {
    let backend = vscodeBackend(trusted: false); backend.activationSuccess = false
    let result = try navigationResult(backend)
    try expect(!result.hostActivated && !result.workspaceFocused && result.needsRecovery, "Failed activation without exact focus requires recovery")
    try expect(result.notice.contains("activation failed") && result.needsAccessibility && !result.workspaceFocused, "AX denial must not hide failed host activation")
    try expect(backend.windowsRead.isEmpty && backend.raised.isEmpty, "No AX work without permission")
}

func testNavigatorFailedActivationWithoutMatchNeedsRecovery() throws {
    let backend = vscodeBackend(); backend.activationSuccess = false
    let result = try navigationResult(backend)
    try expect(!result.hostActivated && !result.workspaceFocused && result.needsRecovery, "Failed activation without exact focus requires recovery")
    try expect(result.notice.contains("activation failed") && !result.workspaceFocused && backend.raised.isEmpty, "Unmatched workspace cannot rescue failed activation")
}

func testNavigatorTerminalActivationAcceptedOrFailed() throws {
    for bundle in ["com.apple.Terminal", "com.googlecode.iterm2"] {
        for accepted in [true, false] {
            let backend = FakeNavigationBackend(); backend.activationSuccess = accepted
            backend.applications = [.init(pid: 8, bundleID: bundle)]
            var record = integrationRecord(); record.host = bundle == "com.apple.Terminal" ? .terminal : .iTerm2
            let result = try navigationResult(backend, record: record)
            try expect(result.hostActivated == accepted && result.needsRecovery == !accepted, "Only a rejected Terminal activation needs recovery")
            try expect(!result.workspaceFocused && !result.needsAccessibility, "Terminal host activation is never exact session focus")
            try expect(result.notice.contains(accepted ? "activation accepted" : "activation failed"), "Terminal notices distinguish accepted and rejected activation")
            try expect(backend.activated == [8] && backend.windowsRead.isEmpty && backend.raised.isEmpty, "Terminal navigation only activates the existing host")
        }
    }
}

func testNavigatorExactRaiseRescuesFailedInitialActivation() throws {
    let backend = vscodeBackend(); backend.activationSuccess = false
    backend.evidence = [.init(id: 3, document: "/one/project", title: "project")]
    let result = try navigationResult(backend)
    try expect(result.hostActivated && result.workspaceFocused && !result.needsRecovery, "Exact raise success includes accepted activation and suppresses recovery")
    try expect(result.workspaceFocused && backend.raised == [3], "Successful exact raise includes host activation even when the first activation failed")
    try expect(result.notice.contains("not selected") && !result.notice.contains("by public macOS APIs"), "Workspace focus does not select a conversation or categorically rule out public APIs")
}

private func navigationAppSource(_ name: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent("Sources/PulseDeckApp/\(name).swift"))
}

func testNavigatorAppModelConditionalRecoveryWiring() throws {
    let source = try navigationAppSource("AppModel")
    let navigation = source.components(separatedBy: "func navigate(_ record: SessionRecord)").last!.components(separatedBy: "func grantAccessibility()").first!
    try expect(navigation.contains("if result.needsRecovery { self.onNavigationRecovery?(current) }")
        && navigation.contains("else { self.onNavigationRecoveryDismissal?() }"), "Automatic recovery is conditional on both host and workspace failure; successful fallback dismisses stale recovery")
    try expect(!navigation.contains("if !result.workspaceFocused"), "Workspace mismatch alone must not trigger recovery")
    try expect(navigation.contains("guard let self, self.live, self.lifecycle == token else { return }"), "Navigation retains lifecycle guards before callbacks")
}

func testNavigatorRecoveryDismissalDoesNotActivatePulseDeck() throws {
    let source = try navigationAppSource("main")
    try expect(source.contains("model.onNavigationRecoveryDismissal = { [weak self] in self?.recoveryWindow?.orderOut(nil) }"), "Dismiss stale recovery with orderOut only, without activating PulseDeck or another window")
}

func testNavigatorExplicitRecoveryContextMenuWiring() throws {
    let model = try navigationAppSource("AppModel"), list = try navigationAppSource("SessionList"), card = try navigationAppSource("OverlayCard")
    try expect(model.contains("func showRecovery(_ record: SessionRecord)"), "Host-only fallback keeps explicit recovery reachable")
    let recovery = model.components(separatedBy: "func showRecovery(_ record: SessionRecord)").last!.components(separatedBy: "func grantAccessibility()").first!
    try expect(recovery.contains("guard live, sessionStoreError == nil, let current = sessions.first(where: { $0.id == record.id })")
        && recovery.contains("onNavigationRecovery?(current)"), "Explicit recovery validates lifecycle and resolves current store identity, not stale row data")
    try expect(list.contains("let onRecover: (SessionRecord) -> Void") && list.contains(".contextMenu {")
        && list.contains("Button(\"Session recovery…\") { onRecover(session) }"), "Recovery is a row context action, not a persistent button")
    try expect(list.contains("Button { onSelect(session) }"), "Normal row click still navigates")
    try expect(card.contains("onSelect: onSession, onRecover: model.showRecovery"), "Overlay wires explicit recovery independently of normal navigation")
}

func testClearAllWaitingWiring() throws {
    let model = try navigationAppSource("AppModel"), list = try navigationAppSource("SessionList"), card = try navigationAppSource("OverlayCard")
    try expect(model.contains("func clearAllWaiting()") && model.contains("sessionCoordinator?.clearWaiting("),
        "Model clears through the coordinator, never by editing the store from the UI")
    try expect(list.contains("Button(\"Clear all\")") && list.contains("onClear"), "Header exposes a Clear all button")
    try expect(list.contains("!sessions.isEmpty"), "Clear all only appears when there are waits")
    try expect(card.contains("onClear: model.clearAllWaiting"), "Overlay wires Clear all to the model")
}

func testNavigatorExistingHostFallbackAndExplicitPermissions() throws {
    let backend = FakeNavigationBackend()
    backend.applications = [.init(pid: 1, bundleID: "com.apple.Terminal"), .init(pid: 2, bundleID: "com.microsoft.VSCode")]
    let callbacks = DispatchQueue(label: "fixture.navigator"), signal = DispatchSemaphore(value: 0)
    let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
    var result: SessionNavigator.Result?
    navigator.navigate(integrationRecord()) { result = $0; signal.signal() }
    try expect(signal.wait(timeout: .now() + 1) == .success, "Fallback completion delivered")
    callbacks.sync {}
    try expect(backend.activated == [2] && backend.prompts == 0 && backend.windowsRead.isEmpty, "Prefer existing VSCode, never prompt on click")
    try expect(result?.needsAccessibility == true && result?.workspaceFocused == false, "Explain Accessibility and do not claim exact conversation")
    navigator.grantAccessibility()
    try expect(backend.prompts == 1, "Only explicit explained Grant action prompts")
    var terminal = integrationRecord(); terminal.host = .terminal
    navigator.navigate(terminal) { result = $0; signal.signal() }
    try expect(signal.wait(timeout: .now() + 1) == .success, "Terminal fallback delivered")
    callbacks.sync {}
    try expect(backend.activated.last == 1 && result?.workspaceFocused == false && result?.needsAccessibility == false, "Terminal activation is not session focus")
    try expect(backend.commands.isEmpty, "Navigation never executes resume")
}

func testNavigatorExactWorkspaceAmbiguityAndExplicitResume() throws {
    let backend = FakeNavigationBackend(); backend.trusted = true
    backend.applications = [.init(pid: 2, bundleID: "com.microsoft.VSCode")]
    backend.evidence = [.init(id: 5, document: "file:///one/project", title: "project")]
    let callbacks = DispatchQueue(label: "fixture.navigator.exact"), signal = DispatchSemaphore(value: 0)
    let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
    var result: SessionNavigator.Result?
    navigator.navigate(integrationRecord()) { result = $0; signal.signal() }
    try expect(signal.wait(timeout: .now() + 2) == .success, "AX evidence handled asynchronously")
    callbacks.sync {}
    try expect(result?.hostActivated == true && result?.needsRecovery == false, "Verified workspace success includes host activation and dismisses recovery")
    try expect(result?.workspaceFocused == true && result?.notice.contains("not selected") == true && backend.raised == [5], "Only verified workspace focus claimed, not conversation")
    backend.evidence.append(.init(id: 6, document: "/one/project", title: "project"))
    navigator.navigate(integrationRecord()) { result = $0; signal.signal() }
    try expect(signal.wait(timeout: .now() + 2) == .success, "Ambiguous fallback delivered")
    callbacks.sync {}
    try expect(result?.workspaceFocused == false && backend.raised == [5], "Ambiguity does not select arbitrary window")
    navigator.resumeInTerminal(integrationRecord(cwd: "/a/'quoted;$()")) { error in
        if error != nil { result = nil }; signal.signal()
    }
    try expect(signal.wait(timeout: .now() + 2) == .success, "Explicit resume executed")
    try expect(backend.commands.count == 1 && backend.commands[0].contains("'\\''"), "Only explicit resume sends quoted command")
    navigator.resumeInTerminal(integrationRecord("--evil")) { error in
        if error == nil { result = nil }; signal.signal()
    }
    try expect(signal.wait(timeout: .now() + 2) == .success, "Invalid resume returns honest error")
    try expect(backend.commands.count == 1, "Invalid ID never reaches execution backend")
}

func testNavigatorStopInvalidatesQueuedResumeCompletion() throws {
    let backend = FakeNavigationBackend(), callbacks = DispatchQueue(label: "fixture.resume.stop")
    let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    var delivered = 0
    callbacks.async { entered.signal(); _ = release.wait(timeout: .now() + 3) }
    try expect(entered.wait(timeout: .now() + 1) == .success, "Publication queue blocked")
    navigator.resumeInTerminal(integrationRecord("--invalid")) { _ in delivered += 1 }
    navigator.stop(); release.signal(); callbacks.sync {}
    // Queue another navigator action to establish that the worker and delivery have drained.
    let signal = DispatchSemaphore(value: 0)
    navigator.navigate(integrationRecord()) { _ in signal.signal() }
    try expect(signal.wait(timeout: .now() + 2) == .success, "New generation remains usable")
    callbacks.sync {}
    try expect(delivered == 0, "Stop invalidates queued resume callbacks")
}

private func withAppleScriptFixture(exitStatus: Int, _ body: (URL, URL) throws -> Void) throws {
    let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!).appendingPathComponent("PulseDeck-script-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("fixture"), recorded = directory.appendingPathComponent("argv")
    // This owned executable records argv; it never interprets or executes the supplied source.
    let fixture = """
    #!/bin/sh
    printf '%s\\0' "$0" "$#" "$@" > '\(recorded.path)'
    printf 'synthetic stdout that must be discarded'
    printf 'synthetic stderr that must be discarded' >&2
    exit \(exitStatus)
    """
    try Data(fixture.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    try body(executable, recorded)
}

func testAppleScriptRunnerPassesExactArgumentAndDiscardsOutput() throws {
    try withAppleScriptFixture(exitStatus: 0) { executable, recorded in
        let command = try NavigationPlan.resumeCommand(for: integrationRecord(cwd: "/a/'quoted;$(touch NEVER)/\\\"snow"))
        let source = "tell application \"Terminal\"\nactivate\ndo script \(NavigationPlan.appleScriptString(command))\nend tell"
        var launches = 0
        let runner = AppleScriptRunner(executableURL: executable, launch: { process in
            try expect(!Thread.isMainThread, "Process launch and wait belong to the worker")
            try expect(process.executableURL == executable && process.executableURL?.path.hasPrefix("/") == true,
                "Process launches the exact absolute executable, never a shell or PATH lookup")
            try expect(process.arguments == ["-e", source], "Source is one unchanged argument after -e")
            try expect((process.standardOutput as? FileHandle)?.fileDescriptor == FileHandle.nullDevice.fileDescriptor
                && (process.standardError as? FileHandle)?.fileDescriptor == FileHandle.nullDevice.fileDescriptor,
                "Both streams go directly to the null device, never pipes or persistent logs")
            launches += 1
            try process.run()
        })
        let backend = FakeNavigationBackend(); backend.onResume = { _ in try runner.run(script: source) }
        let callbacks = DispatchQueue(label: "fixture.script.arguments"), signal = DispatchSemaphore(value: 0)
        let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
        try expect(launches == 0 && !FileManager.default.fileExists(atPath: recorded.path), "Construction never launches a process")
        var failure: String?
        navigator.resumeInTerminal(integrationRecord()) { failure = $0; signal.signal() }
        try expect(signal.wait(timeout: .now() + 3) == .success, "Fixture process completes within test deadline")
        callbacks.sync {}
        try expect(failure == nil && launches == 1, "A successful explicit run launches exactly once")
        let arguments = String(decoding: try Data(contentsOf: recorded), as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        try expect(arguments == [executable.path, "2", "-e", source, ""], "Real child receives the entire escaped multiline script as exactly one argument")
    }
}

func testAppleScriptRunnerNonzeroAndLaunchFailureAreHonest() throws {
    try withAppleScriptFixture(exitStatus: 37) { executable, recorded in
        let runner = AppleScriptRunner(executableURL: executable)
        let backend = FakeNavigationBackend(); backend.onResume = { _ in try runner.run(script: "return 1") }
        let callbacks = DispatchQueue(label: "fixture.script.failure"), signal = DispatchSemaphore(value: 0)
        let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
        var failure: String?
        navigator.resumeInTerminal(integrationRecord()) { failure = $0; signal.signal() }
        try expect(signal.wait(timeout: .now() + 3) == .success, "Nonzero exit completes within test deadline")
        callbacks.sync {}
        try expect(failure?.contains("could not execute") == true, "Real process nonzero exit is not reported as success")
        try expect(backend.commands.count == 1 && FileManager.default.fileExists(atPath: recorded.path), "Failed run is not retried")
        let missing = AppleScriptRunner(executableURL: executable.appendingPathExtension("missing"))
        do {
            try missing.run(script: "return 1")
            throw TestFailure(description: "An unavailable executable must throw")
        } catch is TestFailure { throw TestFailure(description: "An unavailable executable was reported as success") }
        catch { }
    }
}

func testAppleScriptRunnerHarmlessSystemScriptOffMain() throws {
    let callbacks = DispatchQueue(label: "fixture.script.harmless"), signal = DispatchSemaphore(value: 0)
    let backend = FakeNavigationBackend()
    backend.onResume = { _ in
        let runner = AppleScriptRunner(launch: { process in
            try expect(process.executableURL?.path == "/usr/bin/osascript", "Default executable is the absolute system osascript")
            try expect(!Thread.isMainThread, "System process stays off main")
            try process.run()
        })
        // No application target, Apple Event, Accessibility call, or permission prompt.
        try runner.run(script: "return 1 + 1")
    }
    let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
    var failure: String?
    navigator.resumeInTerminal(integrationRecord()) { failure = $0; signal.signal() }
    try expect(signal.wait(timeout: .now() + 5) == .success, "Harmless osascript completes within test deadline")
    callbacks.sync {}
    try expect(failure == nil && backend.resumeOnMain == [false], "Real osascript succeeds off main without automating any application")
}

func testNavigationBackendUsesProcessInsteadOfCocoaScripting() throws {
    let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/PulseDeckMac/SessionNavigator.swift")
    let source = try String(contentsOf: sourceURL)
    try expect(!source.contains("NSAppleScript"), "Resume must not construct or execute Cocoa scripting objects on the navigation worker")
}

func testNavigatorResumeRunsOffMainAndReportsFailure() throws {
    let backend = FakeNavigationBackend(); backend.resumeError = POSIXError(.EIO)
    let callbacks = DispatchQueue(label: "fixture.resume.failure"), signal = DispatchSemaphore(value: 0)
    let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
    try expect(backend.commands.isEmpty, "Constructing a navigator never resumes automatically")
    var failure: String?
    navigator.resumeInTerminal(integrationRecord()) { failure = $0; signal.signal() }
    try expect(signal.wait(timeout: .now() + 2) == .success, "Failed explicit resume completes")
    callbacks.sync {}
    try expect(backend.resumeOnMain == [false], "Resume execution and waiting stay off the UI thread")
    try expect(failure?.contains("could not execute") == true && failure?.contains("no permission bypass") == true,
        "Backend failure is reported honestly without a success claim or retry")
    try expect(backend.commands.count == 1 && backend.prompts == 0, "Failure never retries or requests Accessibility")
}

func testNavigatorStopPreventsQueuedResumeLaunch() throws {
    let backend = FakeNavigationBackend(), callbacks = DispatchQueue(label: "fixture.resume.queued")
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let navigator = SessionNavigator(backend: backend, callbackQueue: callbacks)
    backend.onRunningApplications = { entered.signal(); _ = release.wait(timeout: .now() + 3) }
    navigator.navigate(integrationRecord()) { _ in }
    try expect(entered.wait(timeout: .now() + 2) == .success, "Navigation worker is held before queued resume")
    defer { release.signal() }
    var delivered = 0
    navigator.resumeInTerminal(integrationRecord()) { _ in delivered += 1 }
    navigator.stop()
    backend.onRunningApplications = nil
    release.signal()
    let drained = DispatchSemaphore(value: 0)
    navigator.navigate(integrationRecord()) { _ in drained.signal() }
    try expect(drained.wait(timeout: .now() + 2) == .success, "Worker drains after lifecycle invalidation")
    callbacks.sync {}
    try expect(backend.commands.isEmpty && delivered == 0, "Stopped queued resume neither launches nor publishes")
}

func testSessionCoordinatorPeriodicRetentionAndRestart() throws {
    let signal = DispatchSemaphore(value: 0), callbacks = DispatchQueue(label: "fixture.retention")
    let coordinator = MacSessionCoordinator(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString),
        callbackQueue: callbacks, cleanupInterval: 0.06, refresh: { _ in [] }, onUpdate: { _ in signal.signal() })
    coordinator.start()
    try expect(signal.wait(timeout: .now() + 2) == .success, "Initial refresh")
    try expect(signal.wait(timeout: .now() + 2) == .success, "Retention timer refreshes without file changes")
    coordinator.stop(); callbacks.sync {}
    while signal.wait(timeout: .now()) == .success { }
    try expect(signal.wait(timeout: .now() + 0.2) == .timedOut, "Retention timer canceled on stop")
    coordinator.start(); defer { coordinator.stop() }
    try expect(signal.wait(timeout: .now() + 2) == .success, "Back-to-live gets new snapshot")
}
