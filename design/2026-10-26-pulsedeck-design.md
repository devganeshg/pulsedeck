# PulseDeck macOS Overlay Design

**Date:** 2026-10-26  
**Status:** Approved for implementation planning

## 1. Purpose

PulseDeck is a lightweight, local-only macOS utility that keeps current Apple Silicon performance data and actionable Claude Code sessions visible in a compact floating panel.

The first release targets the user's current Apple Silicon Mac. It is a personal utility distributed outside the Mac App Store because CPU/GPU frequency and temperature collection may require private IOKit, IOReport, or SMC interfaces.

## 2. Scope

### Included

- A native macOS application built with SwiftUI and AppKit.
- A borderless, always-on-top floating panel.
- Standard-card and compact-capsule layouts.
- CPU usage, frequency, temperature, and performance/efficiency core utilization when available.
- GPU usage, frequency, and temperature when available.
- Memory utilization, used and total capacity, and memory-pressure status.
- Claude Code session detection through hooks.
- Session states for running, waiting for permission, and completed/waiting for reply.
- macOS notifications for newly actionable Claude sessions.
- Best-effort navigation to the originating terminal or IDE window.
- A global shortcut, Command-Shift-M, that toggles interactive and click-through modes.
- Independent opacity settings for both modes.
- Refresh-interval configuration, launch at login, local logs, and sensor diagnostics.

### Excluded from the first release

- Mac App Store distribution.
- Intel Mac support or broad calibration across all Apple Silicon models.
- Network synchronization.
- Historical performance charts.
- Claude desktop application or claude.ai monitoring.
- An automatic update service.

## 3. Application Architecture

PulseDeck is an independent, standalone macOS project.

### 3.1 Main application

The main application owns:

- SwiftUI views and settings;
- the AppKit floating panel and menu-bar item;
- system metric collection;
- Claude session-state observation;
- local notifications;
- navigation to terminal or IDE windows;
- persistence of user preferences and window placement.

### 3.2 Hook helper

A small `pulsedeck-hook` command-line executable receives Claude Code hook payloads through standard input and updates a local state file. It does not remain running and must never delay or block Claude Code if PulseDeck is unavailable.

### 3.3 Local storage

Runtime state is stored under:

```text
~/Library/Application Support/PulseDeck/
```

The Claude session-state file is:

```text
~/Library/Application Support/PulseDeck/claude-sessions.json
```

Preferences use the native macOS preferences system. Logs stay on the local machine and are bounded by size or retention.

## 4. User Interface

### 4.1 Standard card

The default card is approximately 320 points wide. Its height adapts to its content. Up to five Claude sessions are visible before the session area becomes scrollable.

```text
┌────────────────────────────────────┐
│ ● PulseDeck                    ◐  ⚙︎ │
├────────────────────────────────────┤
│ CPU       38% · 3.2 GHz · 62°C     │
│ ████████░░░░░░░░░░░░               │
│ P cores 52% · E cores 21%          │
│                                    │
│ GPU       71% · 1.3 GHz · 74°C     │
│ ██████████████░░░░░░               │
│                                    │
│ Memory    68% · 16.3 / 24 GB       │
│ █████████████░░░░░░░               │
│ Pressure: Normal                   │
├────────────────────────────────────┤
│ Claude waiting                  3  │
│ ● web-app · permission required  2m │
│ ● api-server · waiting for reply 5m │
│ ● docs-site · waiting for reply 18m │
└────────────────────────────────────┘
```

Metric rows show an em dash for an unavailable value. A failed field does not hide the row or stop other fields from updating.

### 4.2 Compact capsule

Double-clicking the title region toggles the panel between the standard card and a single-row capsule. The capsule shows CPU usage and temperature, GPU usage and temperature, memory utilization, and the actionable Claude-session count.

### 4.3 Visual state

- Green indicates normal load or pressure.
- Yellow indicates elevated load, temperature, or memory pressure.
- Red indicates critical load or temperature, critical memory pressure, or a Claude session waiting for permission.
- The exact warning and critical temperature thresholds are defined per available sensor semantics during implementation and exposed in diagnostics; PulseDeck must not claim a threshold for an unidentified sensor.
- Resource utilization uses 85% as the default red threshold. Yellow begins at 60%.

## 5. Window Behavior

PulseDeck uses an AppKit `NSPanel` with SwiftUI content.

- The panel is borderless and always on top.
- It appears across macOS Spaces and does not appear in the Dock.
- The menu-bar item remains available for settings, mode switching, diagnostics, and quitting.
- Dragging the title region moves the panel.
- Window position, display, mode, and compact state persist across launches.
- If a stored display is disconnected, the panel moves into the visible bounds of the current primary display.

### 5.1 Interactive mode

- The panel accepts clicks, scrolling, and dragging.
- It uses the configured interactive opacity, defaulting to 90%.
- Claude session rows can be selected.

### 5.2 Click-through mode

- Command-Shift-M toggles this mode globally.
- The panel uses the configured click-through opacity, defaulting to 35%.
- The entire panel ignores mouse events, does not activate PulseDeck, and preserves focus in the underlying application.
- Pressing Command-Shift-M again restores interactive mode.
- The menu-bar item offers an alternative recovery path if the shortcut conflicts with another application.

If the shortcut cannot be registered, settings display the conflict and allow a replacement shortcut.

## 6. System Metric Collection

The default sample interval is two seconds. Each collector runs independently so one unavailable source cannot suppress other metrics.

| Metric | Primary source | Degraded behavior |
|---|---|---|
| CPU utilization | Mach `host_processor_info` | Show unavailable and retry |
| P-core/E-core utilization | IOReport grouping | Show total CPU only |
| CPU frequency | IOReport performance state | Show unavailable unless a defensible current-frequency value can be derived |
| CPU temperature | SMC/IOKit | Show unavailable |
| GPU utilization | IOReport GPU channels | Show unavailable and retry |
| GPU frequency | IOReport performance state | Show unavailable unless a defensible current-frequency value can be derived |
| GPU temperature | SMC/IOKit | Show unavailable |
| Memory utilization | Mach VM statistics | Show unavailable and retry |
| Memory pressure | Dispatch memory-pressure source | Show the latest known state or unavailable |

Frequency values are current-performance-state estimates, not guarantees of instantaneous internal clock speed. PulseDeck labels them accordingly in diagnostics.

At launch, sensor discovery maps channels available on the current machine. Unsupported or unidentified channels remain unavailable; the application must not fabricate values.

The first release does not use a continuously privileged helper or invoke `powermetrics` with repeated administrator prompts.

## 7. Claude Code Integration

### 7.1 Hooks

PulseDeck installs entries for three Claude Code events:

- `Notification` records permission or input waits.
- `Stop` records task completion and waiting for user reply.
- `UserPromptSubmit` returns the session to running state.

The installer shows the proposed configuration before applying it. It merges PulseDeck entries with existing hook configuration and never replaces unrelated hooks. An uninstall action removes only entries owned by PulseDeck.

### 7.2 Session record

Each record contains:

- Claude session ID;
- project path and display name;
- state: `running`, `waitingForPermission`, or `waitingForReply`;
- state-change timestamp;
- host application identity;
- process ID, TTY, and available window hints;
- the minimum information needed to resume the session.

The helper writes to a temporary file and atomically replaces the state file. The main application observes file changes and reloads records. Corrupt state is preserved as a backup before a clean store is created.

Stale records whose host process no longer exists are removed according to an implementation-defined retention period. The chosen retention period must be explicit in the implementation plan and user settings or diagnostics.

### 7.3 Ordering and notification

Actionable sessions are ordered as follows:

1. waiting for permission;
2. completed and waiting for reply;
3. most recently changed first within each state.

A newly actionable state may trigger a macOS notification. The same state transition for the same session is not notified more than once.

### 7.4 Session navigation

Selecting a session performs best-effort navigation:

1. Use recorded host application, PID, TTY, working directory, and window hints to locate the original Terminal, iTerm2, or Visual Studio Code window or tab.
2. If located, activate the host and focus the matching window or tab.
3. If exact navigation fails, activate the host application and offer fallback actions:
   - copy the working directory;
   - copy the session ID;
   - open a new terminal and run `claude --resume <session-id>`.

Full support is prioritized for the user's actual host application. Other hosts degrade to activation and resume actions.

## 8. Permissions and Privacy

All data stays on the local machine. PulseDeck has no network component.

Permissions are requested only when needed:

- Notifications are optional.
- Accessibility permission enables precise window focus; without it, PulseDeck activates only the host application.
- Automation permission is requested only when controlling Terminal or iTerm2 windows or tabs requires it.
- Metric collection must not require repeated administrator authentication.

## 9. Error Handling

- Collectors fail independently and retry on later sample cycles.
- Repeated collection failures use a reduced retry rate and return to the configured interval after recovery.
- Hook-helper failures are logged locally and always return quickly enough not to obstruct Claude Code.
- Corrupt session state is backed up and replaced with an empty valid store.
- Unavailable temperature or frequency sensors are shown as unsupported, not estimated from unrelated values.
- Application exit or crash cannot leave any system-wide click-through or input state behind because click-through behavior belongs only to PulseDeck's panel.
- If a display topology change puts the panel off-screen, PulseDeck restores it to visible bounds.

## 10. Validation

### 10.1 System metrics

- Compare CPU, GPU, and memory readings against Activity Monitor while accounting for different sampling windows.
- Exercise CPU and GPU workloads and observe utilization, temperature, and color-state transitions.
- Verify sleep/wake, display connection changes, and multi-display movement.
- Simulate missing sensor channels and confirm remaining metrics continue updating.

### 10.2 Claude sessions

- Run multiple concurrent Claude Code sessions and verify independent state.
- Verify `running → waitingForPermission → running`.
- Verify `running → waitingForReply → running`.
- Verify notification deduplication, stale-session cleanup, corrupt-state recovery, and host-process termination.
- Test the primary host application fully and confirm graceful fallback for Terminal, iTerm2, and Visual Studio Code.

### 10.3 Window behavior

- Verify Command-Shift-M while arbitrary applications are in front.
- Confirm click-through mode with an underlying clickable control, rather than relying only on opacity.
- Verify dragging, compact-mode toggling, settings persistence, and menu-bar recovery.
- Confirm the panel neither moves off-screen nor steals input focus in click-through mode.

## 11. Acceptance Criteria

The first release is accepted when:

1. The application launches as a menu-bar utility and restores a visible floating panel.
2. Available CPU, GPU, and memory values update at the configured interval without requiring continuous administrator privileges.
3. Unsupported frequency or temperature fields are clearly marked without affecting supported metrics.
4. Command-Shift-M reliably toggles between interactive and click-through behavior.
5. Opacity is independently configurable for both modes.
6. Claude Code hook installation preserves unrelated configuration and detects permission waits, completion waits, and resumed activity.
7. New actionable sessions appear in the panel and optional notifications are deduplicated.
8. Selecting a session focuses the original host when possible and otherwise provides a safe resume path.
9. Standard and compact layouts, display placement, and settings persist across relaunches.
10. The application remains local-only and does not transmit metrics, session data, or logs.

## 12. Implementation Clarifications After API Research

These clarifications preserve the approved UI and feature scope and resolve limitations found in the installed tools and published hook contracts.

- Build with Swift Package Manager using the existing command-line tools; a full Xcode installation is not a prerequisite. Compile and SDK compatibility must still be tested before making a build-success claim.
- Visual Studio Code is the primary host. Exact integrated-terminal tab targeting is not a public VS Code API. Navigation therefore targets the matching workspace window where possible and provides explicit copy/resume actions when exact targeting is unavailable. Do not open a second live session automatically.
- Hook payloads reliably identify a session and working directory, not a host window, TTY, or PID. Host-process/window information is optional, derived locally when possible, and never required to show a waiting session.
- The three hooks in Section 7.1 are the base. Add `PermissionRequest` for immediate permission waits, `PostToolUse` and `PostToolUseFailure` for clearing resolved permission waits, and `SessionEnd` for lifecycle cleanup after confirming support in the installed Claude Code version. Existing hooks remain untouched.
- Newer optional hook fields and notification types are decoded defensively. A Stop carrying active background tasks is not treated as final completion. API availability is verified against captured payloads on the installed version, rather than assumed from newer online documentation.
- Use an interprocess lock around the complete session-store read/modify/replace transaction; atomic replacement alone does not prevent lost updates from concurrent Claude sessions. Watch the directory, not the replaced file inode.
- Do not infer process death from an absent optional PID. A confirmed-dead process or explicit session-end event starts a 24-hour retention period; unknown liveness records expire after seven days without activity. Retention is disclosed in diagnostics.
- Initial memory pressure must be measured or displayed as unknown until a pressure event is observed; merely installing a dispatch event source does not establish a normal baseline.
- Sensor calibration and actual click-through, global-hotkey, notification, and window-focus behavior require a real desktop run. Restricted sandbox execution is not evidence that these features have been verified.
