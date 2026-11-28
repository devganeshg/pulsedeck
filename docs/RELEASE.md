# Release Process

## Local ad-hoc build

```bash
cd source/PulseDeck
./scripts/build-app.sh "$PWD/dist/PulseDeck-1.0.0.app"
./scripts/verify-app.sh "$PWD/dist/PulseDeck-1.0.0.app"
```

Ad-hoc builds are suitable for local development only. They are not notarized and macOS permissions may be tied to a development signature.

## Signed and notarized release

Before publishing:

1. Use a Developer ID Application certificate.
2. Set `CFBundleIdentifier`, version, icon, and signing identity consistently.
3. Sign nested executables and the app bundle.
4. Create a notarization ZIP or submission archive.
5. Staple the notarization ticket.
6. Verify with:

```bash
codesign --verify --strict --deep PulseDeck.app
spctl --assess --type execute --verbose=4 PulseDeck.app
```

Publish only assets signed and verified for the exact release tag. Include SHA-256 checksums and clear manual-desktop-validation status.
