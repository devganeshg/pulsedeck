# Contributing

## Development environment

- Apple Silicon Mac
- macOS 13 or later
- Swift 5.10-compatible Command Line Tools or Xcode

Read [START-HERE-FOR-AI.md](START-HERE-FOR-AI.md), [PRODUCT STATUS](docs/PRODUCT-STATUS.md), [ARCHITECTURE](docs/ARCHITECTURE.md), and [BUILD AND TEST](docs/BUILD-AND-TEST.md) before making changes.

## Workflow

1. Create a focused branch.
2. Add or update tests before behavior changes.
3. Run the complete workflow from `source/PulseDeck/`:

```bash
./scripts/build-app.sh "$PWD/dist/PulseDeck-change-name.app"
./scripts/verify-app.sh "$PWD/dist/PulseDeck-change-name.app"
/usr/bin/codesign --verify --strict --deep "$PWD/dist/PulseDeck-change-name.app"
/usr/bin/python3 Packaging/test-packaging.py "$PWD/dist/PulseDeck-change-name.app"
```

Never overwrite an existing app bundle. Never modify real Claude settings or runtime state during tests. Hook changes require preview and explicit confirmation.

## Pull requests

- Keep changes surgical and explain behavior changes.
- Include automated test coverage.
- Separate automated verification from manual desktop validation.
- Do not add private session transcripts, credentials, logs, notification databases, or user settings.
