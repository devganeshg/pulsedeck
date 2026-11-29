# Contributing

Thanks for helping improve PulseDeck. Please read the [Code of Conduct](CODE_OF_CONDUCT.md) and report security issues privately as described in [SECURITY.md](SECURITY.md).

## Development environment

| Platform | Requirements | Source |
|---|---|---|
| macOS | Apple Silicon, macOS 13+, Swift 5.10 (Xcode or Command Line Tools) | [`source/PulseDeck/`](source/PulseDeck) |
| Windows | Windows 10/11, .NET 8 SDK, VS C++ build tools (native hook) | [`source/PulseDeck.Windows/`](source/PulseDeck.Windows) |

Useful background: [Architecture](docs/ARCHITECTURE.md), [Build and test](docs/BUILD-AND-TEST.md), [Product status](docs/PRODUCT-STATUS.md), [Windows README](source/PulseDeck.Windows/README.md).

## Engineering rules

- **Tests first.** Add or update a failing test before changing behavior, then run the full suite.
- **Keep the layers separate.** Platform-neutral logic lives in `PulseDeckCore` (macOS) and `PulseDeck.Core` (Windows); OS integration and UI stay in the platform projects; the hook helper stays short-lived.
- **Never invent values.** If a sensor, permission or session state is unknown, show it as unavailable rather than guessing.
- **Never block Claude Code.** The hook helper reads stdin, updates local state, prints nothing and always exits successfully.
- **Preview before confirm.** Claude settings change only after the user reviews a preview and confirms. Preserve unrelated settings and hooks, and never change the owned hook command format between releases (existing users' hooks must stay recognized).
- **Protect user data.** Tests use temporary directories. Never modify real Claude settings, session state or system permissions while developing or testing.
- **Be honest about verification.** Automated results do not prove desktop behavior such as hotkeys, notifications or window focus; state what was checked manually.

## Build and test

macOS, from `source/PulseDeck/` (refuses to overwrite an existing app):

```bash
./scripts/build-app.sh "$PWD/dist/PulseDeck-change-name.app"
./scripts/verify-app.sh "$PWD/dist/PulseDeck-change-name.app"
```

Windows, from `source/PulseDeck.Windows/`:

```powershell
./scripts/publish.ps1
./scripts/smoke-test-hook.ps1 -PublishDirectory artifacts\PulseDeck-win-x64
```

The Windows core tests also run on macOS or Linux: `dotnet test tests/PulseDeck.Core.Tests`.

## Branding

The logo source is [`branding/pulsedeck-logo.svg`](branding/pulsedeck-logo.svg). After changing it, run `branding/scripts/build-assets.sh` (macOS) to regenerate every app icon, and the Screenshots workflow to refresh README images.

## Pull requests

- Keep changes focused and explain behavior changes.
- Include automated test coverage.
- Separate automated verification from manual desktop checks.
- Do not add session transcripts, credentials, logs, notification databases or personal settings.
