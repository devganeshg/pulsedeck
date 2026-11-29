# macOS Architecture

This document describes the macOS app in `source/PulseDeck/`. The Windows app's structure is described in the [Windows README](../source/PulseDeck.Windows/README.md#project-layout).

## Technology and deployment

- Swift 5.10 and Swift Package Manager;
- macOS 13 deployment target;
- arm64 executable for Apple Silicon;
- SwiftUI views with AppKit window, menu-bar, workspace, and accessibility integration;
- Mach, IOKit, IOReport, SMC, Carbon, and UserNotifications platform APIs;
- no third-party package dependency and no network service.

The custom `PulseDeckTests` executable is used instead of XCTest so the package can be tested with the available Command Line Tools environment.

## Modules

| Module | Path | Responsibility |
|---|---|---|
| `PulseDeckCore` | `Sources/PulseDeckCore/` | Pure models and logic: metrics, preferences, window placement, Claude events, state reduction, presentation, notification deduplication, navigation plans, and settings transformations |
| `CPulseDeckSensors` | `Sources/CPulseDeckSensors/` | C ABI for IOReport and SMC sensor discovery/readings |
| `PulseDeckMac` | `Sources/PulseDeckMac/` | macOS collectors, panel/window behavior, hotkey, session store/watcher, hook installer, notifications, navigation, login item, and diagnostics |
| `PulseDeckApp` | `Sources/PulseDeckApp/` | SwiftUI app model, overlay card, session list, settings, diagnostics, and recovery UI |
| `PulseDeckHook` | `Sources/PulseDeckHook/main.swift` | Short-lived stdin hook helper that reduces events into the local session store |
| `PulseDeckTests` | `Tests/` | Custom executable test runner and all unit/integration-style tests |
| Packaging | `Packaging/`, `scripts/` | Info.plist, icon, clean build, ad-hoc signing, static/runtime headless verification, and packaging tests |

## Runtime data flow

### Hardware metrics

1. `MetricCoordinator` schedules independent collectors at the configured interval.
2. `MachSampler`, `MemoryPressureMonitor`, `SensorBridge`, and the C sensor targets gather available readings.
3. Each reading carries a value, capture time, source, and availability state.
4. `AppModel` publishes the latest `MetricSnapshot` to the SwiftUI metric rows.
5. One unavailable collector does not suppress unrelated metrics. Unavailable values remain unavailable rather than being inferred from unrelated sensors.

### Claude Code sessions

1. PulseDeck-owned Claude hook entries invoke `Contents/Helpers/pulsedeck-hook` asynchronously.
2. The helper decodes the stdin payload, derives only explicitly supported event semantics, and updates `SessionStore`.
3. `SessionReducer` produces running, permission-waiting, reply-waiting, or inactive state as appropriate.
4. `SessionDirectoryWatcher` observes store changes and `MacSessionCoordinator` reloads off the main thread.
5. `AppModel` publishes ordered waiting sessions to `SessionList` and sends newly actionable transitions through `NotificationService`.
6. Selecting a row or notification reloads current state before `SessionNavigator` attempts host/window navigation. Stale payloads must not open a session.

The owned hook events in the current source are `Notification`, `Stop`, `UserPromptSubmit`, `SessionStart`, `SessionEnd`, `PermissionRequest`, `PostToolUse`, and `PostToolUseFailure`.

## Local storage and concurrency

Runtime state is stored under:

```text
~/Library/Application Support/PulseDeck/
```

The current session file is `sessions.json`, with `.sessions.lock` providing an approximately 250 ms nonblocking `flock` transaction budget. State is versioned, size-limited, owned by the current user, written with restrictive permissions, and atomically replaced. Corrupt raw state bytes are not copied into backups; a fixed redacted corruption marker is used.

Retention in the current store:

- confirmed ended/dead sessions are removed after 24 hours;
- records with unknown liveness are removed after seven days without activity;
- plain reads do not silently perform retention writes.

The coordinator, store worker, callback queue, and app lifecycle tokens prevent stale asynchronous results from being published after stop, sleep, or reinitialization. Preserve these lifecycle checks when changing asynchronous code.

## Clear all semantics

`SessionList` shows **Clear all** only when waiting records are loaded, the store is healthy, and the list is nonempty. The action flows through:

```text
SessionList → AppModel.clearAllWaiting
            → MacSessionCoordinator.clearWaiting
            → SessionStore.clearWaiting(matching:at:)
```

The store matches both session identity and `stateChangedAt`. Therefore it deletes only the same waits represented by the user's snapshot. A session that resumed before the click is retained, and a later wait creates a fresh record transition that can appear again.

## Hooks and settings safety

`CoreHookConfiguration` is a pure settings transformation. `MacHookInstaller` handles protected filesystem operations and preview/apply behavior. Ownership requires the exact PulseDeck command shape with `--pulsedeck-owned=v2` (unchanged across releases so existing hooks stay recognized); unrelated hooks and settings must survive install and uninstall. Invalid settings are rejected rather than rewritten.

The app never applies hook changes at launch or during a status refresh. Only the confirmation path applies a preview.

External tools that rewrite `~/.claude/settings.json`, including profile-switching tools, can remove PulseDeck-owned entries. Reinstallation through the preview/confirm UI is the supported recovery path.

## Navigation and notifications

Navigation is best effort. VS Code is prioritized for returning to the original host/workspace; Terminal/iTerm and generic host activation use the available recorded metadata. Exact window or tab focus can require Accessibility or Automation permission. Fallback recovery offers safe copy/resume actions rather than claiming success.

Notification deduplication uses session identity and state-change information. Clicking a notification resolves the current record before navigation. The visible notification sender name can be influenced by macOS LaunchServices registration of previously installed app bundles.

## Portability boundary

`PulseDeckCore` holds the platform-neutral behavior (event parsing, session state machine, hook settings transformation). The Windows app in `source/PulseDeck.Windows/` ports that behavior to C# with its own tests and replaces the AppKit, Mach, IOKit, Carbon and UserNotifications integrations with Win32/WPF equivalents. The macOS `.app` and helper cannot run on Windows.
