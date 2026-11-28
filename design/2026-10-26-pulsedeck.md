# PulseDeck Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a local-only native macOS floating monitor for CPU, GPU, memory, and actionable Claude Code conversations, with adjustable opacity and Command-Shift-M click-through switching.

**Architecture:** A Swift Package contains a testable core library, native macOS integration library, SwiftUI/AppKit application, and short-lived hook executable. Resource samplers and Claude event ingestion update independent observable state; an NSPanel displays that state and a menu-bar item provides recovery and settings. The application never makes network requests or changes Claude settings without preview and confirmation.

**Tech Stack:** Swift 5.10, Swift Package Manager, XCTest, AppKit, SwiftUI, Foundation, Mach, IOKit, dynamically loaded IOReport, Carbon hotkeys, Accessibility, UserNotifications, ServiceManagement, POSIX flock.

---

## Execution constraints and decisions

- Approved spec: `docs/superpowers/specs/2026-10-26-pulsedeck-design.md`, including the API-research clarifications in Section 12.
- Work in a dedicated isolated checkout. Do not create another worktree or operate in an unrelated workspace.
- Stage an independent Swift package at `PulseDeck/` within this isolated checkout. Do not add dependencies on unrelated workspaces, business repositories, or external frameworks. Its directory must be independently movable; do not initialize a second Git repository or move it outside the checkout without the user's instruction.
- The user approved implementation but did not authorize Git commits. At task checkpoints inspect diffs; do not commit or push.
- Existing command-line compiler reports Swift 5.10 and arm64. Full Xcode is not selected. First test SDK/compiler compatibility; SwiftPM packaging does not inherently require Xcode, but successful compilation is not yet established.
- Keep all shell commands sandboxed. Use `$TMPDIR` for transient compiler caches. Never work around denied sensor, desktop, configuration, or filesystem access by disabling the sandbox.
- Use current local documentation and synthetic hook fixtures to verify Claude version compatibility. Installed version observed during research: 2.1.153. Newer online-doc fields must remain optional.
- VS Code is the user's primary Claude host. Exact integrated-terminal tab focus is not a public API. Target the matching workspace window with AX when unambiguous, then activate the application and show copy/resume actions. Never automatically launch a duplicate session on a navigation miss.
- Default sampling: 2 seconds; selectable 1, 2, or 5 seconds. After three consecutive failures for a private collector, retry it every 30 seconds; healthy collectors retain their normal intervals.
- Retention: 24 hours after explicit session end or confirmed process death; seven days with no activity for unknown liveness. Never delete a live session on age alone.
- Log rotation: two files, each at most 1 MiB; record error categories and sensor labels, not prompts, transcripts, auth tokens, or tool inputs.
- Generic utilization colors: green below 60%, yellow 60–84.999%, red at least 85%. Memory uses actual pressure color, not percentage. A known temperature may be displayed without severity when hardware-safe thresholds are unverified.
- Human input text, tool commands, transcript content, and IDE lock-file auth tokens are not persisted or logged.

## File structure and responsibilities

All following paths are relative to `PulseDeck/` unless prefixed with `docs/`.

```text
PulseDeck/
  Package.swift
  .gitignore
  Sources/
    PulseDeckCore/
      Metrics.swift                 # Values, freshness, provenance, display formatting
      MetricMath.swift              # Pure delta/utilization/memory/frequency calculations
      Preferences.swift             # Codable settings and bounds
      WindowPlacement.swift         # Visible-frame clamping without desktop dependencies
      ClaudeEvent.swift             # Minimal optional-field hook decoder
      SessionRecord.swift           # Codable records, child identity and liveness
      SessionReducer.swift          # Pure event transitions, ordering, deduplication
      SessionStore.swift            # Locked atomic read/modify/write
      HookConfiguration.swift       # Pure owned-entry merge/remove and diff
      NavigationRequest.swift       # Typed host navigation and safe resume arguments
    PulseDeckMac/
      MachSampler.swift             # CPU tick and VM collection with correct ownership
      MemoryPressureMonitor.swift   # Known/unknown pressure and event observation
      SensorBridge.swift            # Swift interface and per-sensor metadata
      MetricCoordinator.swift       # Isolated queues, freshness, retry and wake handling
      SessionDirectoryWatcher.swift # Parent-directory event observation
      HostResolver.swift            # Best-effort local process/workspace correlation
      SessionNavigator.swift        # VS Code AX focus; explicit fallback actions
      GlobalHotKey.swift            # Register/unregister configurable Carbon hotkey
      OverlayPanel.swift            # Nonactivating NSPanel; drag/focus semantics
      OverlayController.swift       # Mode, geometry, display changes, persistence
      NotificationService.swift     # Optional authorization and deduplicated delivery
      HookInstaller.swift           # Confirmed settings installation/removal
      LoginItemService.swift        # SMAppService main-app registration and status
      DiagnosticLog.swift           # Bounded local diagnostic logging
    CPulseDeckSensors/
      include/PulseDeckSensors.h     # Small status-tagged C ABI; opaque resource handles
      IOReportSensors.c             # Verified runtime symbols and channel sampling
      SMCSensors.c                  # Verified SMC read ABI and temperature decoding
    PulseDeckApp/
      main.swift                    # NSApplication and delegate composition
      AppModel.swift                # Main-actor observable snapshot
      OverlayCard.swift             # Approved 320-point card and capsule
      MetricRow.swift               # Accessible metric/progress presentation
      SessionList.swift             # Actionable rows and empty/overflow states
      SettingsView.swift            # Opacities, interval, hotkey, notifications, login
      DiagnosticsView.swift         # Provenance, availability, liveness and errors
      MenuBarController.swift       # Show, settings, toggle, diagnostics and quit
    PulseDeckHook/
      main.swift                    # Bounded stdin, event ingestion, always exit zero
  Tests/
    PulseDeckCoreTests/
      MetricMathTests.swift
      PreferencesTests.swift
      WindowPlacementTests.swift
      ClaudeEventTests.swift
      SessionReducerTests.swift
      SessionStoreTests.swift
      HookConfigurationTests.swift
      NavigationRequestTests.swift
    PulseDeckMacTests/
      CollectorSchedulingTests.swift
      OverlayControllerTests.swift
      HostResolverTests.swift
      NotificationServiceTests.swift
  Tests/Fixtures/                    # Synthetic payloads and sensor samples only
  Packaging/
    Info.plist
  scripts/
    build-app.sh                    # Release build, bundle, plist, ad-hoc signing
    verify-app.sh                   # Tests, bundle validation, signature validation
  dist/PulseDeck.app/                # Ignored build output
```

Do not add an abstraction only because it appears in the tree: each file is created in its owning task and must immediately have an exercised responsibility. Core models must not import AppKit; macOS services may be tested through injected small closures for clocks, application lists, and notification delivery.

## Task 1: Establish a buildable independent package

**Files:** Create `Package.swift`, `.gitignore`, `Sources/PulseDeckCore/Metrics.swift`, `Sources/PulseDeckApp/main.swift`, `Sources/PulseDeckHook/main.swift`, `Tests/PulseDeckCoreTests/MetricMathTests.swift`.

- [ ] Create a Swift 5.10 package, macOS 13 deployment minimum, with products `PulseDeck` and `pulsedeck-hook`. Initially include `PulseDeckCore`, app and hook executable targets, and `PulseDeckCoreTests`. Add `PulseDeckMac` and the C target when their first real files land.

```swift
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PulseDeck",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "PulseDeck", targets: ["PulseDeckApp"]),
        .executable(name: "pulsedeck-hook", targets: ["PulseDeckHook"])
    ],
    targets: [
        .target(name: "PulseDeckCore"),
        .executableTarget(name: "PulseDeckApp", dependencies: ["PulseDeckCore"]),
        .executableTarget(name: "PulseDeckHook", dependencies: ["PulseDeckCore"]),
        .testTarget(name: "PulseDeckCoreTests", dependencies: ["PulseDeckCore"])
    ]
)
```

- [ ] Write a failing test against the not-yet-defined severity function, then run `swift test --package-path PulseDeck --filter MetricMathTests`. Expected: compiler failure naming `UtilizationLevel` until production code exists.

```swift
import XCTest
@testable import PulseDeckCore

final class MetricMathTests: XCTestCase {
    func testUtilizationThresholds() {
        XCTAssertEqual(UtilizationLevel(percent: 59.9), .normal)
        XCTAssertEqual(UtilizationLevel(percent: 60), .warning)
        XCTAssertEqual(UtilizationLevel(percent: 85), .critical)
    }
}
```

- [ ] Implement and rerun the test; expected PASS.

```swift
public enum UtilizationLevel: Equatable {
    case normal, warning, critical
    public init(percent: Double) {
        self = percent >= 85 ? .critical : percent >= 60 ? .warning : .normal
    }
}
```

- [ ] Add a minimal AppKit entry point that sets `.accessory` activation policy and starts `NSApplication.shared.run()`. Add a hook entry point that reads bounded input and immediately exits zero until Task 8 owns ingestion. Build with `swift build --package-path PulseDeck`.
- [ ] If manifest/compiler cache writes fail, set `CLANG_MODULE_CACHE_PATH` and `SWIFT_MODULECACHE_PATH` to children of `$TMPDIR` and use SwiftPM's `--scratch-path PulseDeck/.build`. If the SDK rejects Swift 5.10, report the exact compiler error and request compatible command-line tools; do not install Xcode speculatively.
- [ ] Add `.build/`, `.swiftpm/`, and `dist/` to the package ignore file. Inspect the new-file diff; do not commit.

## Task 2: Define truthful metric data and preference models

**Files:** Create `MetricMath.swift`, `Preferences.swift`, `WindowPlacement.swift`; extend `Metrics.swift`; create `PreferencesTests.swift`, `WindowPlacementTests.swift`; extend `MetricMathTests.swift`.

- [ ] Add failing tests for CPU deltas, first-sample unavailability, counter reset, zero elapsed ticks, frequency weighted by residence time, and memory units.

```swift
func testCPUPercentageUsesDeltas() {
    let first = CPUTicks(user: 10, system: 10, idle: 80, nice: 0)
    let next = CPUTicks(user: 30, system: 20, idle: 150, nice: 0)
    XCTAssertEqual(cpuPercent(previous: first, current: next)!, 30, accuracy: 0.001)
    XCTAssertNil(cpuPercent(previous: next, current: first))
    XCTAssertNil(cpuPercent(previous: next, current: next))
}

func testFrequencyUsesOnlyActiveResidency() {
    XCTAssertEqual(activeFrequencyMHz([
        FrequencyState(mhz: 1000, ticks: 10, isIdle: false),
        FrequencyState(mhz: 2000, ticks: 30, isIdle: false),
        FrequencyState(mhz: 0, ticks: 100, isIdle: true)
    ])!, 1750, accuracy: 0.001)
}
```

- [ ] Run the filtered tests and observe missing-model failures. Implement immutable `CPUTicks`, `FrequencyState`, `ProcessorMetrics`, `MemoryMetrics`, `MetricSnapshot`, and `MetricReading` records. `MetricReading` carries optional value, capture time, source, sensor label, and availability reason; a stale value must be identifiable as stale.
- [ ] Implement delta math: `busyDelta / totalDelta * 100`, guarding counter reset and zero totals. Normalize all-core CPU to 0–100%. Frequency uses only active states whose names and frequency units were verified, never state index as MHz.
- [ ] Define memory-used semantics as `(active + inactive + wired + compressed - purgeable - external) * pageSize`, clamped to `0...physicalMemory`; all intermediate values use signed or checked arithmetic. Compare this definition to Activity Monitor on the target machine before calling it calibrated. Use decimal GB in UI and expose the formula in diagnostics.
- [ ] Use `MemoryPressure` cases `.unknown`, `.normal`, `.warning`, `.critical`. Add a test that a pressure observer starts unknown rather than asserting normal before its first measured value.
- [ ] Add Codable preferences with defaults 0.90/0.35 opacity, 2-second sampling, noncompact interactive mode, notifications disabled until authorization, and Command-Shift-M. Opacity is clamped to 0.10–1.00; intervals are restricted to 1/2/5 seconds.
- [ ] Test on-screen geometry using CoreGraphics rectangles: a wholly off-screen saved frame is clamped to the primary visible frame; a disconnected display cannot leave an unreachable title region. Preserve negative origins for monitors left of the primary screen.
- [ ] Run `swift test --package-path PulseDeck --filter 'MetricMathTests|PreferencesTests|WindowPlacementTests'`. Expected: all cases pass; review the diff.

## Task 3: Deliver the live CPU/memory sampling baseline

**Files:** Create `Sources/PulseDeckMac/MachSampler.swift`, `MemoryPressureMonitor.swift`, `MetricCoordinator.swift`, `DiagnosticLog.swift`, `Tests/PulseDeckMacTests/CollectorSchedulingTests.swift`; modify `Package.swift`.

- [ ] Add the macOS library target and its test target. Write failing tests for independent retries and freshness using injected sample closures and an injected monotonic clock.

```swift
func testFailingGPUDoesNotSuppressCPU() async {
    let coordinator = MetricCoordinator(
        cpu: { .success(42) }, gpu: { .unavailable("missing channel") }
    )
    let result = await coordinator.sample()
    XCTAssertEqual(result.cpu.usage.value, 42)
    XCTAssertNil(result.gpu.usage.value)
}
```

- [ ] Run `swift test --package-path PulseDeck --filter CollectorSchedulingTests`; expect failure until coordinator and sampler contracts exist. Keep hardware acquisition outside the pure test.
- [ ] Implement CPU sampling through `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`; free the returned allocation with `vm_deallocate` using the returned count and integer stride. Preserve the previous tick sample and report unknown on the first capture.
- [ ] Implement VM statistics with `host_statistics64(HOST_VM_INFO64)`, obtain the actual page size and physical memory, and pass counters to Task 2 math. Release owned Mach ports. Sampling errors become per-field unavailable results.
- [ ] Implement a retained dispatch memory-pressure source listening for normal/warning/critical events. Initial status is unknown unless a validated initial system query returns a known value. Do not infer pressure from memory percentage.
- [ ] Schedule CPU/memory and private sensors off the main thread, without overlapping samples from one collector. After three private-collector failures wait 30 seconds; test success resets the backoff and other collectors continue at two seconds.
- [ ] Rotate two 1-MiB diagnostic logs without prompts, tool inputs, transcripts or secrets. Record sampler category, OS error, monotonic time and sensor metadata only.
- [ ] Reset CPU baselines and private subscriptions on wake. Run `swift test --package-path PulseDeck` and a bounded `--diagnose` sample mode once wired in Task 4; report sandbox denials rather than interpreting them as absent hardware.

## Task 4: Discover and calibrate private sensors on this Mac

**Files:** Create `CPulseDeckSensors/include/PulseDeckSensors.h`, `IOReportSensors.c`, `SMCSensors.c`, `PulseDeckMac/SensorBridge.swift`; modify `MetricCoordinator.swift`, `Package.swift`, `PulseDeckApp/main.swift`; extend `MetricMathTests.swift`.

- [ ] Write failing parser tests with synthetic channel metadata and samples. Verify explicit Hz/MHz conversion, active-only residency weighting, zero-active-time unavailability, unknown channels ignored, SMC data-length rejection, finite Celsius values only, and independent CPU/GPU sensor identity.

```swift
func testUnknownResidencyChannelCannotBecomeFrequency() {
    let channel = SensorChannel(name: "PSTATE_7", unit: "unknown", values: [7, 10])
    XCTAssertNil(SensorDecoder.frequencyMHz(channel))
}
```

- [ ] Verify IOReport function signatures and SMC request/response structure layout against a current inspectable source before adding any unsafe binding. Record the inspected source URL and ABI checks in the plan's execution notes. Do not copy code without checking its license. Do not guess a signature from a symbol name.
- [ ] Implement a narrow C interface returning status codes and finite doubles, opaque IOReport/SMC handles, a status message, and explicit close functions. Use `dlopen`/`dlsym` for IOReport and check every required symbol before calling it. A missing library is unsupported, not a crash.
- [ ] Enumerate channels, capture two IOReport samples separated by the normal interval, and compute deltas. Subscribe only to needed CPU/GPU groups after discovery. Release every retained CF value, subscription and dynamic-library handle through the correct ownership rules.
- [ ] For utilization, identify active/idle counters or verified GPU performance statistics; ensure percentages lie in 0–100% and do not substitute power consumption for utilization. For frequency, match DVFS tables only when channel-to-table association and Hz units are observed on this machine.
- [ ] Open AppleSMC with IOKit, verify key metadata and byte size before reading, support verified float/FP88/SP78 temperature representations, and reject nonfinite or physically impossible results. Map CPU and GPU temperature labels separately. If only a package sensor is available, label it package temperature rather than claiming a GPU sensor.
- [ ] Implement `PulseDeck --diagnose` as a bounded two-sample JSON report including model, chip where permitted, OS, sensor labels, provenance, readings and denied/unsupported distinctions. It must not install hooks, request notification access or start the overlay.
- [ ] Run `swift test --package-path PulseDeck` and `swift run --package-path PulseDeck PulseDeck --diagnose`. If the sandbox denies IOKit or model discovery, provide the exact diagnostic command for the user's `!` shell. Validate actual hardware before claiming frequency/temperature support.
- [ ] Compare readings at idle and during an ordinary local workload; do not run unbounded stress tests. Expose valid readings without temperature severity until safe thresholds are verified. This task is not complete merely because unsupported values render gracefully.

## Task 5: Show the approved card and capsule with live values

**Files:** Create `PulseDeckApp/AppModel.swift`, `OverlayCard.swift`, `MetricRow.swift`, `SessionList.swift`, `MenuBarController.swift`; create `PulseDeckMac/OverlayPanel.swift`, `OverlayController.swift`; modify `main.swift`; create `OverlayControllerTests.swift`.

- [ ] Write failing tests for toggle behavior and bounds restoration. Define a small injected panel interface for these tests; production uses NSPanel.

```swift
func testClickThroughSetsIndependentOpacityAndIgnoresMouse() {
    let panel = RecordingPanel()
    let controller = OverlayController(panel: panel, preferences: Preferences())
    controller.setClickThrough(true)
    XCTAssertTrue(panel.ignoresMouseEvents)
    XCTAssertEqual(panel.alphaValue, 0.35, accuracy: 0.001)
    controller.setClickThrough(false)
    XCTAssertFalse(panel.ignoresMouseEvents)
    XCTAssertEqual(panel.alphaValue, 0.90, accuracy: 0.001)
}
```

- [ ] Run `swift test --package-path PulseDeck --filter OverlayControllerTests`; then implement the controller, a borderless nonactivating NSPanel, transparent background, shadow, `.floating` level and `[.canJoinAllSpaces, .fullScreenAuxiliary]` collection behavior. Do not use screen-saver window level.
- [ ] Implement a title-only NSView drag handle: single drag uses `performDrag(with:)`, double click toggles compact mode. Do not make metric sliders or session buttons into drag regions. Panel content should accept keyboard interaction only when explicitly needed.
- [ ] Build the 320-point card matching the approved mockup, inserting memory below GPU. Show percent/GHz/Celsius on CPU/GPU, P/E line only when supported, used/total GB and measured memory pressure. Use monospaced digits and accessible text labels. The capsule includes CPU/GPU usage and temperatures, memory percentage and waiting count.
- [ ] Session UI initially receives an empty array, shows a clear no-waits state, and scrolls only beyond five rows. Do not place mock waiting sessions into production state.
- [ ] Add menu entries: show/hide panel, toggle click-through, settings, diagnostics, quit. Keep the menu usable when the overlay ignores mouse events.
- [ ] Observe screen-layout changes and panel movement; persist visible-frame-relative placement, display UUID and compact state. Restore to a visible screen on missing display. Run tests and `swift build --package-path PulseDeck`.
- [ ] Package and launch after Task 11 adds bundle metadata; inspect real UI before marking this task visually verified. Take a local screenshot if desktop access allows it; otherwise explicitly track manual validation as outstanding.

## Task 6: Wire hotkey, settings, diagnostics and login item

**Files:** Create `PulseDeckMac/GlobalHotKey.swift`, `LoginItemService.swift`, `PulseDeckApp/SettingsView.swift`, `DiagnosticsView.swift`; extend `MenuBarController.swift`, `OverlayControllerTests.swift`, `PreferencesTests.swift`.

- [ ] Add failing tests for hotkey-registration failure preserving menu-bar recovery, preference round-trip, resampling on interval changes and setting opacity without toggling mode. Run filtered tests and observe failures.
- [ ] Register Command-Shift-M using Carbon `RegisterEventHotKey` with M's keycode and `cmdKey | shiftKey`. Install and retain one event handler; invoke the mode switch on the main actor. Remove the registration/handler on quit or rebind. Do not install global keyboard-monitor event taps or request input-monitoring access.
- [ ] Add a recording control restricted to valid modifier/key combinations and display registration failures; do not replace the previous working shortcut until the new registration succeeds.
- [ ] Implement sliders for each mode (10–100%), refresh picker (1/2/5 seconds), notification preference, hook install/uninstall buttons, current shortcut, and login toggle. Use one retained settings window, opened explicitly from the gear or menu.
- [ ] Implement diagnostics for chip/OS where readable, metric availability, source/sensor identity, estimated frequency semantics, sampler retry status, hook health/version, retention and last navigation error. Never show secrets.
- [ ] Use `SMAppService.mainApp.register()` / `.unregister()` only on user toggle. Reflect `.requiresApproval` and `.notRegistered` honestly; opening the login pane is an explicit action. Development `swift run` is not proof of login-item operation.
- [ ] Run all tests and build. Verify the menu recovery path exists even if hotkey registration fails; defer OS-global behavior verification to Task 12.

## Task 7: Model hook events as a deterministic state machine

**Files:** Create `PulseDeckCore/ClaudeEvent.swift`, `SessionRecord.swift`, `SessionReducer.swift`, `Tests/PulseDeckCoreTests/ClaudeEventTests.swift`, `SessionReducerTests.swift`, synthetic JSON fixtures.

- [ ] Write decoding tests against minimal installed-version payloads. Unknown keys and newer optional fields are accepted; missing required `session_id`, `cwd` or event name is rejected. Drop `prompt`, `tool_input`, transcript content and message bodies after classification.

```swift
func testPermissionThenToolCompletionReturnsToRunning() throws {
    let waiting = ClaudeEvent(sessionID: "s1", cwd: "/work", kind: .permissionRequest)
    let done = ClaudeEvent(sessionID: "s1", cwd: "/work", kind: .postToolUse)
    var state = SessionReducer()
    state.apply(waiting, at: Date(timeIntervalSince1970: 10))
    XCTAssertEqual(state.records["s1"]?.state, .waitingForPermission)
    state.apply(done, at: Date(timeIntervalSince1970: 11))
    XCTAssertEqual(state.records["s1"]?.state, .running)
}
```

- [ ] Run `swift test --package-path PulseDeck --filter 'ClaudeEventTests|SessionReducerTests'`; implement decoder/reducer only after failure.
- [ ] Implement explicit event transitions: prompt/start/tool completion/tool failure → running; PermissionRequest or permission notification → waitingForPermission; idle/input-wait notification or final Stop → waitingForReply; SessionEnd → ended lifecycle marker. Unrelated notification types are ignored.
- [ ] Do not mark a Stop final when supported optional background-task/cron arrays indicate active work. Missing optional arrays preserve the older-version Stop behavior. Record this detection limitation in diagnostics.
- [ ] Give child-agent events separate compound identity when `agent_id` exists. Do not let child completion overwrite the parent record. For agent notifications lacking an identifier, do not manufacture separate conversations; retain project/session identity.
- [ ] Track `lastActivityAt` separately from `stateChangedAt`. Consecutive duplicate waits do not change stateChangedAt or trigger another notification; re-entering a wait after running creates a new transition.
- [ ] Test permission-first and newest-first ordering, duplicate Stop/Notification, two projects with the same basename, optional PID, explicit end, active background work, and unknown event names. All tests pass before integrating storage.

## Task 8: Make concurrent hook ingestion reliable and nonblocking

**Files:** Create `PulseDeckCore/SessionStore.swift`, `SessionStoreTests.swift`, `PulseDeckMac/SessionDirectoryWatcher.swift`, `HostResolver.swift`, `HostResolverTests.swift`; implement `PulseDeckHook/main.swift`.

- [ ] Write failing tests using per-test temporary directories: 50 concurrent updates preserve all sessions; corrupt JSON is backed up once; locked store returns within 250 ms; replaced-file updates are observed; optional PID is not considered dead; stale unknown records expire after seven days.
- [ ] Lock a stable `.sessions.lock` file with `flock(LOCK_EX | LOCK_NB)` around the entire read/reduce/write transaction. Retry for at most 250 ms; on timeout log a bounded error and return. Do not lock the JSON file that is replaced.
- [ ] Create directories user-only and session-state files mode 0600. Write encoded state to a unique same-directory temporary file, flush/close and rename it atomically; do not overwrite via a shared fixed temp name. Always unlock and clean the owned temp file on failure.
- [ ] Bound hook input at 1 MiB and fail quickly on malformed/oversized input. The executable prints nothing, emits no hook decision, never exits 2, and exits zero even if parsing or writing fails. No network, subprocess shell, or LLM calls.
- [ ] Host metadata is best effort: environment/process ancestry where available and workspace matching when unambiguous. Hook payloads do not promise a PID/TTY. If reading IDE lock metadata, deserialize only PID/workspace/name, ignore the auth token, and do not treat undocumented files as authoritative.
- [ ] Watch the parent directory using a filesystem dispatch source because atomic rename changes the JSON inode. Coalesce bursts for 100 ms, decode off-main, publish valid state on-main; handle directory deletion/recreation and reload once on wake.
- [ ] Run `swift test --package-path PulseDeck --filter 'SessionStoreTests|HostResolverTests'`, then pipe a synthetic Stop fixture to the built helper using a test-only `--state-directory` path and assert state side effects plus exit zero. Never test against real Claude settings/state by default.
- [ ] Apply the 24-hour ended/confirmed-dead and seven-day unknown cleanup policies; cleanup uses the same store lock and cannot race ingestion. Disclose cleanup status in diagnostics.

## Task 9: Safely preview, install and uninstall owned hooks

**Files:** Create `PulseDeckCore/HookConfiguration.swift`, `HookConfigurationTests.swift`, `PulseDeckMac/HookInstaller.swift`; extend `SettingsView.swift`.

- [ ] Write failing pure-JSON tests for preserving permissions/env/hooks, idempotent installation, retaining unrelated entries in a mixed matcher group, owned-only uninstall, malformed settings, helper path containing spaces/quotes and concurrent settings changes.
- [ ] Build owned command entries using a safely shell-quoted stable installed helper path, not a worktree or temporary build path. Use compatible `type: command`, `async: true`, short timeout and a `|| true` safety wrapper. Avoid newer `args` or `onFailure` fields until installed-version support is verified.

```swift
func shellQuote(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
```

- [ ] Own entries by the exact generated helper command and a versioned `--pulsedeck-owned=v1` argument understood by the helper. Do not add unrecognized fields to Claude's schema. Install events Notification, Stop, UserPromptSubmit plus verified PermissionRequest, PostToolUse, PostToolUseFailure and SessionEnd support. A failed support check is shown in the preview instead of writing an unsupported entry.
- [ ] Read the current selected settings file before constructing changes. Preview event names and before/after JSON for PulseDeck entries without exposing unrelated secrets. Require explicit Install/Uninstall confirmation. If settings do not exist, require explicit consent to create them; do not create a global file silently.
- [ ] Re-read settings immediately before the confirmed write and refuse if the reviewed version changed. Preserve unrelated JSON values, create a private dated backup, then replace atomically. Do not defeat a read-only or managed settings restriction.
- [ ] Copy the signed hook executable into the user-approved stable Application Support location before generating its command. Never alter actual `~/.claude/settings.json` from sandboxed development tests. If write access is denied, show the reviewed configuration and user command instead of trying another forbidden write method.
- [ ] Run `swift test --package-path PulseDeck --filter HookConfigurationTests` and fixture pipe tests before installation. After the user installs, ask them to reload via `/hooks` or restart Claude Code; only captured real events prove the integration is live.

## Task 10: Display actionable sessions, notifications and VS Code navigation

**Files:** Create `PulseDeckCore/NavigationRequest.swift`, `NavigationRequestTests.swift`, `PulseDeckMac/SessionNavigator.swift`, `NotificationService.swift`, `NotificationServiceTests.swift`; connect `AppModel.swift`, `SessionList.swift`, `HostResolver.swift`.

- [ ] Write failing tests for wait sorting, duplicate notification suppression across app restarts, re-notifying a later distinct wait, unknown host fallback, ambiguous workspace match, unsafe session IDs and shell-sensitive workspace paths.

```swift
func testResumeIsAnArgumentVectorNotShellInterpolation() throws {
    let request = try ResumeRequest(sessionID: "abc-123", directory: "/work/a b")
    XCTAssertEqual(request.arguments, ["--resume", "abc-123"])
    XCTAssertEqual(request.directory, "/work/a b")
    XCTAssertThrowsError(try ResumeRequest(sessionID: "--help", directory: "/work"))
}
```

- [ ] Publish only actionable sessions to the card; count and color permission/reply states correctly. Clear waits on prompt/tool activity; clicking does not falsely mark a conversation replied to. Relative waiting duration refreshes independently of metrics.
- [ ] Persist notification delivery keys by session identity and stateChangedAt only after successful scheduling. Request UserNotifications permission on explicit opt-in. Denial remains off without repeated prompts; notification clicks invoke the same navigation request as a row.
- [ ] Activate `com.microsoft.VSCode`; with AX consent inspect existing windows and focus one unique workspace-title match. Do not use `code -r` speculatively because it can replace another window's workspace. Do not search terminal content or guess which of several same-name windows is correct.
- [ ] If no exact match exists, activate the host and show explicit actions to copy directory, copy session ID, or resume in a new terminal. Explain that exact integrated-terminal tab selection is unavailable without a separate extension; do not add an extension to this release.
- [ ] Resume only when the user chooses it. Validate IDs as safe non-option tokens, construct `Process` executable plus argument arrays for CLI work, and properly quote/escape both shell text and AppleScript separately if opening Terminal requires Apple Events. Never interpolate untrusted raw hook values into a shell or script.
- [ ] Terminal/iTerm2 support is best effort: exact TTY/session match only when recorded and available; otherwise activate app and expose the same fallback. Request Automation only for an explicit action that needs it, not at launch.
- [ ] Run all tests and verify no URLSession or outgoing network client is introduced. Exercise real VS Code navigation in Task 12, not with a mock-only assertion.

## Task 11: Package a locally runnable application without Xcode

**Files:** Create `Packaging/Info.plist`, `scripts/build-app.sh`, `scripts/verify-app.sh`; modify `Package.swift` only for verified framework links; extend login-item integration if required by the actual app bundle.

- [ ] Create the app metadata with `CFBundleIdentifier=local.pulsedeck.app`, executable `PulseDeck`, name `PulseDeck`, bundle type `APPL`, version `0.1.0`, `LSUIElement=true`, minimum OS 13, and a precise `NSAppleEventsUsageDescription`. No App Sandbox entitlement is introduced; this is a locally used non-App-Store app.
- [ ] Write a failing packaging check expecting `dist/PulseDeck.app/Contents/MacOS/PulseDeck`, bundled hook and valid Info.plist. Run it before creating the packaging script and observe missing-bundle failure.
- [ ] Implement `scripts/build-app.sh` with `set -euo pipefail`, path resolution relative to the script, `swift build -c release --package-path "$ROOT"`, and `swift build -c release --show-bin-path`. Create a fresh uniquely named staging app under `dist/`, copy both executables and plist, ad-hoc sign nested helper then main app, and publish only to an unused or explicitly approved output destination. Do not overwrite an existing user app or use broad `rm -rf` cleanup.
- [ ] Ad-hoc signing commands are `codesign --force --sign - <owned-helper>` and then `codesign --force --sign - <owned-app>`. No notarization or Apple ID is required. Describe permission prompts being reset by changed development signatures as a development limitation.
- [ ] Verify with `plutil -lint <bundle>/Contents/Info.plist`, `codesign --verify --deep --strict <bundle>`, `file <bundle>/Contents/MacOS/PulseDeck`, and `swift test --package-path PulseDeck`. Expect a valid plist, arm64 executable, valid signature, and passing tests. Gate release packaging on these results.
- [ ] Do not install into `/Applications`, register login launch, or modify hooks as a packaging side effect. Deliver the independently movable package and local `.app` path. Launch only the completed owned build and retain test output.

## Task 12: Verify the real app and close the delivery loop

**Files:** Modify only files identified by observed failures; update the checkboxes and execution evidence in this plan. Do not create extra report documents without request.

- [ ] Invoke `run` to launch the owned bundled `.app` and `verify` for actual behavior validation. Run `superpowers:systematic-debugging` before changing code for any failure. Use `superpowers:verification-before-completion` before a completion claim.
- [ ] Run `swift test --package-path PulseDeck`, release packaging, plist/signature checks, and `PulseDeck --diagnose`; retain command outcomes including denied or unsupported capabilities.
- [ ] Open the app in the real desktop session. Inspect standard-card spacing, memory row, no-waits state, five-row scroll behavior, capsule, both opacities and settings. If automation access is unavailable, provide one short manual test sequence rather than claiming observation.
- [ ] Put an ordinary clickable window beneath PulseDeck. Verify clicks interact with PulseDeck in interactive mode, reach that underlying window in click-through mode, and Command-Shift-M toggles with VS Code focused without stealing typing focus. Verify menu recovery and an intentional hotkey conflict.
- [ ] Verify drag, title double-click, sleep/wake, relaunch persistence, an external display disconnect if one is present, and visible-frame restoration. Do not claim untested monitor topology support was observed.
- [ ] With the user's permission, install the previewed hooks and capture real transitions from two harmless local sessions: run → permission wait → approval/tool completion → run, and run → Stop → reply wait → next prompt → run. Verify one notification per transition and original VS Code workspace navigation/fallback.
- [ ] Compare CPU/GPU/memory with Activity Monitor over matching intervals; record actual sensor availability and source. An unavailable temperature/frequency is acceptable only when diagnosed honestly, not because the required collector was left unimplemented.
- [ ] Verify enable/disable login registration on the built bundle only after user action; undo test registration unless the user wants it enabled. Verify PulseDeck-only hook uninstall preserves all existing unrelated hooks.
- [ ] Invoke `superpowers:requesting-code-review`; fix substantiated concurrency, memory ownership, shell/AppleScript injection, permissions and focus findings. Rerun impacted and full verification.
- [ ] Report the `.app` and source paths, actual verified features, remaining hardware/desktop limitations, and exact user-side validation command if access is blocked. Do not claim the feature is finished when only the plan or mocked tests exist. No Git commit/push without explicit authorization.

## Plan self-review and requirement mapping

| Spec requirement | Implementing tasks |
|---|---|
| Native self-contained application | 1, 5, 11 |
| CPU/GPU utilization, frequency, temperature, P/E data | 2, 3, 4, 12 |
| Memory capacity, percentage, pressure | 2, 3, 5, 12 |
| Standard/capsule UI and session overflow | 5, 10, 12 |
| Click-through, opacity, global hotkey, menu recovery | 5, 6, 12 |
| Window persistence, Spaces, display changes | 2, 5, 12 |
| Session transitions, concurrency, cleanup, unknown host | 7, 8, 10 |
| Safe hook preview, install, uninstall | 9, 12 |
| Notifications and permission denial | 6, 10, 12 |
| VS Code navigation and explicit safe fallback | 8, 10, 12 |
| Login item | 6, 11, 12 |
| Logging, provenance, sensor failure/backoff | 2, 3, 4, 6 |
| Local-only/privacy, no continuous sudo | 4, 8, 9, 10 |
| Tests, actual desktop observation, signed local app | 1–12 |

### Execution order

Execute Tasks 1–2 first. Tasks 3–6 and Tasks 7–9 can then be developed as independent feature lines with fixed core interfaces; do not have concurrent agents edit Package.swift or AppModel.swift. Integrate Task 10 after both lines. Packaging and real-device verification follow. The coordinator reviews every diff and executes integration personally; delegation does not replace understanding.

### Checkpoints

1. Task 1: compiler/SDK and test runner actually work.
2. Tasks 3–5: a real overlay and live baseline metrics exist, before Claude configuration changes.
3. Tasks 7–10: synthetic concurrent events and safe navigation pass before user hook installation.
4. Tasks 11–12: runnable application plus observed hardware, desktop and live-hook behavior.

## Execution notes

- Toolchain verification: AppKit/SwiftUI compilation succeeds with Swift 5.10 and macOS 14.4 SDK; the selected CommandLineTools installation has no XCTest. Replace the planned XCTest targets with one dependency-free `PulseDeckTests` executable (path `Tests`) and a small throwing-assertion runner. Keep feature-specific test files and red/green evidence; run via `swift run --package-path PulseDeck PulseDeckTests`. Do not emulate XCTest or add a third-party framework. All `swift test` commands below are superseded by this executable runner; application behavior and acceptance criteria remain unchanged.
- Planning verified Swift 5.10 and clang 15 binaries via direct command-line-tool paths. Full application compilation is Task 1.
- Published hooks reference: https://code.claude.com/docs/en/hooks.md
- Published VS Code integration reference: https://code.claude.com/docs/en/vs-code.md
- API research found newer optional fields than the installed Claude version. Runtime fixtures and installed-schema checks take precedence over assumptions from those documents.
- No application implementation, settings modification, package build, or runtime behavior has been completed as part of writing this plan.
- Task 4 review fixes (2026-10-27): removed all live pmgr E1/P5/GPU9 DVFS-table discovery and positional frequency association. Matching active-state/table lengths do not establish channel identity, particularly on M4. Live frequency now accepts only explicit finite Hz/MHz state labels; unknown active labels keep residency utilization but return unsupported frequency. `fm_decode_dvfs` remains an isolated byte/unit parser for synthetic diagnostics, not evidence that any live channel uses that table. No validated channel/table metadata is available in this sandbox, so no additional mapping path is enabled.
- Task 4 ABI evidence supplied by prior inspected research: freedomtan's BSD-3-Clause IOReport reference, https://github.com/freedomtan/test-ioreport/blob/main/test_ioreport.m; macmon's MIT references, https://cdn.jsdelivr.net/gh/vladkens/macmon@main/src/sources.rs and https://cdn.jsdelivr.net/gh/vladkens/macmon@main/src/metrics.rs. The implementation is independent, not copied source. Verified ABI notes: IOReport copy-channels takes two CFString arguments and three uint64 arguments; subscription takes desired channels and an output subscribed-channels dictionary; samples consume that output dictionary; delta takes earlier/later dictionaries and a reserved CFType argument. State count/index are int32, residency is int64, Get strings/channels are borrowed, and retained Copy/Create values are released. Required symbols are checked with dlsym; the macOS 14.4 SDK libIOReport.tbd exports were rechecked locally during this review. These checks verify bindings, not live frequency mappings or calibration.
- Task 4 SMC ABI notes: naturally aligned request/response size 80, alignment 4; component sizes version 6, limits 16, key info 12; offsets key 0, version 4, limits 12, key info 28, result/status/command 40/41/42, data32 44, payload 48 are enforced by C static assertions. Connection type 0, struct selector 2, read-only commands 9 (metadata), 5 (read), and 8 (enumerate) are used; command 6 is never sent. Returned length/result, metadata length, temperature format and finite plausible values are validated. Known CPU/GPU-associated keys remain explicitly uncalibrated.
- Task 4 concurrency contract: `SensorBridge.init(acquire:resetHardware:clock:maxCacheAge:)` is lazy and performs no hardware calls. `sampleGPU()` is the only acquisition path and executes driver work on the bridge's private serial worker; `sampleCPU(merging:)`, `chip` and `diagnosticFields()` read only the independent snapshot cache. CPU supplements expire after six seconds by default (configurable); expired available fields become stale with no numeric value and retain their capture time. `reset()` invalidates immediately, increments generation, and queues actual C reset behind acquisition; pre-reset queued/in-flight requests cannot refill the cache. Close is idempotent and queues driver cleanup. Production `acquire`/`resetHardware` closure seams exercise this same scheduling/cache machinery in tests without fake C hardware calls.
- Task 4 coordinator integration: `MetricCoordinator.init(cpu:memory:gpu:resetCPU:resetGPU:invalidatePrivateCache:...)` adds a synchronous, driver-free cache invalidation closure, bound to `sensors.reset` by the live initializer. CPU baseline reset and GPU reset/acquisition remain ordered only on their own workers; the cross-worker sensorResets group is removed. CPU can publish Mach utilization and rebaseline after wake while private acquisition/reset is blocked. CPU supplements can first appear on the next CPU cadence. Diagnostics explicitly request `sampleGPU()` before reading cached fields, never acquiring via CPU.
- Task 4 TDD verification: the original matching-table regression failed with invented MHz; four concurrency/cache assertions failed before fixes, and queued-pre-reset plus physical off-main acquisition assertions also failed before their respective corrections. The final custom executable passes 80/80 tests (76 existing registrations, two corrected expectations and four new tests). All Swift products build with direct CommandLineTools Swift, SDKROOT macOS 14.4, SwiftPM --disable-sandbox inside the enforced outer sandbox, and caches/config/security paths beneath $TMPDIR. The known CommandLineTools XCTest-platform-path warning remains; no XCTest is used.
- Task 4 bounded app diagnostic verification: a temporary, ad-hoc-signed bundle at $TMPDIR/pulsedeck-task4-review.aS0vRi/PulseDeck.app passed signature verification and its actual Contents/MacOS/PulseDeck --diagnose returned exactly two samples in 0.999 seconds, timedOut=false. Observed chip Apple M4 Pro, OS 27.0.1 (26A434); Mach CPU was unavailable at baseline then 6.323529411764706%. All six IOReport fields remained unavailable with no OS error; both SMC temperatures were denied with -536870174 (0xe00002e2, not permitted), with null values. JSON evidence is $TMPDIR/pulsedeck-task4-review.aS0vRi/diagnose.json. This is diagnostic-only verification, not Task 11 packaging or a UI check.
- Task 4 calibration remains blocked: sandbox observations provide no live IOReport channel/state metadata or temperature readings. Do not claim frequency/temperature support, validated table associations, or idle/load calibration. For explicit user-side validation run `PulseDeck/.build/debug/PulseDeck --diagnose` from the checkout root and inspect actual channel evidence before enabling any additional association. No commits, global configuration edits, or Task 5 UI work were performed.
