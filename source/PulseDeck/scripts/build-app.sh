#!/bin/bash
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
if [[ $# -gt 1 ]]; then
    printf 'Usage: %s [absolute/output/PulseDeck.app]\n' "$0" >&2
    exit 2
fi
DESTINATION="${1:-$ROOT/dist/PulseDeck.app}"

# Refuse existing outputs (including dangling symlinks) before any build work.
# Only the default dist parent may be created; custom parents must exist.
/usr/bin/python3 -c '
import os
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
if not path.is_absolute() or path.suffix != ".app" or ".." in path.parts:
    sys.exit("Output must be an absolute .app path without parent traversal.")
for part in reversed((path, *path.parents)):
    if part.is_symlink():
        sys.exit(f"Refusing symlink output path: {part}")
if os.path.lexists(path):
    sys.exit(f"Refusing existing output: {path}")
parent = path.parent
if not parent.exists() and str(parent) == sys.argv[2]:
    # Its package parent has already been checked above.
    parent.mkdir(mode=0o755)
if not parent.is_dir():
    sys.exit(f"Output parent must already be a directory: {parent}")
' "$DESTINATION" "$ROOT/dist"

: "${TMPDIR:?TMPDIR must point to a writable temporary directory}"
[[ -d "$TMPDIR" ]] || { printf 'Missing TMPDIR: %s\n' "$TMPDIR" >&2; exit 1; }
CACHE="$(/usr/bin/mktemp -d "${TMPDIR%/}/pulsedeck-build.XXXXXX")"
STAGING=""
trap 'status=$?; if [[ $status -ne 0 ]]; then printf "Build failed; logs: %s\nOwned staging retained (if created): %s\n" "$CACHE" "$STAGING" >&2; fi' EXIT
mkdir "$CACHE/modules" "$CACHE/swiftpm" "$CACHE/config" "$CACHE/security"
export CLANG_MODULE_CACHE_PATH="$CACHE/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$CACHE/modules"
export SDKROOT="${SDKROOT:-$(/usr/bin/xcrun --sdk macosx --show-sdk-path)}"
SWIFT="$(/usr/bin/xcrun --find swift)"
# This disables only SwiftPM's nested sandbox; the caller's sandbox stays in force.
FLAGS=(--package-path "$ROOT" --scratch-path "$CACHE/build" --cache-path "$CACHE/swiftpm"
       --config-path "$CACHE/config" --security-path "$CACHE/security" --disable-sandbox
       --triple arm64-apple-macosx13.0 --sdk "$SDKROOT")
run_step() {
    local log="$1"
    shift
    if ! "$@" >"$CACHE/$log" 2>&1; then
        printf 'Command failed; see %s\n' "$CACHE/$log" >&2
        /usr/bin/tail -n 100 "$CACHE/$log" >&2
        return 1
    fi
}
printf 'Logs and compiler caches: %s\n' "$CACHE"
run_step debug-helper.log "$SWIFT" build "${FLAGS[@]}" -c debug --product pulsedeck-hook
run_step debug-tests.log "$SWIFT" build "${FLAGS[@]}" -c debug --product PulseDeckTests
DEBUG_BIN_DIR="$("$SWIFT" build "${FLAGS[@]}" -c debug --show-bin-path)"
# Invoke the absolute executable: Swift 5.10 swift run can expose a relative
# argv[0] for an external scratch directory, breaking sibling-helper discovery.
run_step tests.log "$DEBUG_BIN_DIR/PulseDeckTests"
/usr/bin/python3 -c '
import pathlib
import re
import sys
text = pathlib.Path(sys.argv[1]).read_text()
match = re.search(r"^(\d+)/(\d+) tests passed$", text, re.M)
if not match or match[1] != match[2] or int(match[2]) == 0:
    sys.exit("Custom test runner did not report a full passing suite.")
print(match[0])
' "$CACHE/tests.log"

# Build only final products: the custom @testable runner is debug-only.
# Do not pass -enable-testing to either release build.
run_step release-app.log "$SWIFT" build "${FLAGS[@]}" -v -c release --product PulseDeck
run_step release-helper.log "$SWIFT" build "${FLAGS[@]}" -v -c release --product pulsedeck-hook
BIN_DIR="$("$SWIFT" build "${FLAGS[@]}" -c release --show-bin-path)"

PARENT="$(dirname -- "$DESTINATION")"
STAGING="$(/usr/bin/mktemp -d "$PARENT/.pulsedeck-staging.XXXXXX")"
APP="$STAGING/PulseDeck.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
/bin/cp "$ROOT/Packaging/Info.plist" "$APP/Contents/Info.plist"
/bin/cp "$ROOT/Packaging/PulseDeck.icns" "$APP/Contents/Resources/PulseDeck.icns"
# Swift 5.10 Bundle.module searches beside the executable, not Contents/Resources;
# the packaged title loader explicitly resolves this bundle from resourceURL.
/bin/cp -R "$BIN_DIR/PulseDeck_PulseDeckMac.bundle" "$APP/Contents/Resources/PulseDeck_PulseDeckMac.bundle"
/bin/cp "$BIN_DIR/PulseDeck" "$APP/Contents/MacOS/PulseDeck"
/bin/cp "$BIN_DIR/pulsedeck-hook" "$APP/Contents/Helpers/pulsedeck-hook"
for binary in "$APP/Contents/MacOS/PulseDeck" "$APP/Contents/Helpers/pulsedeck-hook"; do
    while IFS= read -r runtime_path; do
        [[ "$runtime_path" == /Library/Developer/CommandLineTools/usr/lib/swift-* ]] && 
            /usr/bin/install_name_tool -delete_rpath "$runtime_path" "$binary"
    done < <(/usr/bin/otool -l "$binary" | /usr/bin/awk '$1 == "cmd" && $2 == "LC_RPATH" { getline; getline; print $2 }')
done
/bin/chmod 755 "$APP/Contents/MacOS/PulseDeck" "$APP/Contents/Helpers/pulsedeck-hook"
/usr/bin/codesign --force --sign - --timestamp=none "$APP/Contents/Helpers/pulsedeck-hook"
/usr/bin/codesign --force --sign - --timestamp=none "$APP"
run_step verify.log "$ROOT/scripts/verify-app.sh" "$APP"
run_step packaging-tests.log /usr/bin/python3 "$ROOT/Packaging/test-packaging.py" "$APP"

# macOS RENAME_EXCL atomically publishes on the same filesystem, without a
# check-then-mv race or mv's surprising move-inside-an-existing-directory behavior.
/usr/bin/python3 -c '
import ctypes
import os
import pathlib
import sys
source, destination = map(pathlib.Path, sys.argv[1:])
for part in reversed((destination, *destination.parents)):
    if part.is_symlink():
        sys.exit(f"Refusing symlink output path: {part}")
libc = ctypes.CDLL(None, use_errno=True)
rename = libc.renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
rename.restype = ctypes.c_int
if rename(os.fsencode(source), os.fsencode(destination), 0x00000004) != 0:
    error = ctypes.get_errno()
    raise OSError(error, os.strerror(error), str(destination))
' "$APP" "$DESTINATION"
/bin/rmdir "$STAGING"
printf 'Verified, ad-hoc signed app: %s\n' "$DESTINATION"
printf 'Verification: %s/verify.log\nPackaging tests: %s/packaging-tests.log\n' "$CACHE" "$CACHE"
/usr/bin/shasum -a 256 "$DESTINATION/Contents/MacOS/PulseDeck" "$DESTINATION/Contents/Helpers/pulsedeck-hook"
printf 'Local ad-hoc builds are not notarized; changed development signatures may reset permissions.\n'
