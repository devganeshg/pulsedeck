#!/bin/bash
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
if [[ $# -gt 1 ]]; then
    printf 'Usage: %s [path/to/PulseDeck.app] (headless verification only)\n' "$0" >&2
    exit 2
fi
APP="${1:-$ROOT/dist/PulseDeck.app}"
# Verification never builds, installs, registers services, or launches the UI.
# Full debug custom tests are mandatory in build-app.sh, not repeated here.
/usr/bin/python3 -c '
from collections import Counter
import math
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import json
import struct
import zlib

app = Path(os.path.abspath(sys.argv[1]))

def require(condition, message):
    if not condition:
        sys.exit(message)

def command(*args):
    result = subprocess.run(args, capture_output=True, text=True, timeout=30)
    require(result.returncode == 0, f"Command failed: {args!r}\n{result.stdout}{result.stderr}")
    if args[0] in ("/usr/bin/codesign", "/usr/bin/plutil"):
        return result.stdout + result.stderr
    if result.stderr:
        print(result.stderr, file=sys.stderr, end="")
    return result.stdout

for part in (app, *app.parents):
    require(not part.is_symlink(), f"Refusing symlink bundle path: {part}")
require(app.suffix == ".app" and app.is_dir(), f"Missing app bundle: {app}")
# A generated bundle has no links; reject them before following any file.
for directory, dirs, files in os.walk(app):
    for name in dirs + files:
        path = Path(directory) / name
        require(not path.is_symlink(), f"Unexpected bundle symlink: {path}")
info_path = app / "Contents/Info.plist"
require(info_path.is_file(), f"Missing Info.plist: {info_path}")
print(command("/usr/bin/plutil", "-lint", str(info_path)), end="")
with info_path.open("rb") as stream:
    info = plistlib.load(stream)
expected = {
    "CFBundleIdentifier": "local.pulsedeck.app", "CFBundleExecutable": "PulseDeck",
    "CFBundleName": "PulseDeck", "CFBundleDisplayName": "PulseDeck", "CFBundlePackageType": "APPL",
    "CFBundleIconFile": "PulseDeck",
    "CFBundleShortVersionString": "1.0.3", "CFBundleVersion": "103",
    "LSMinimumSystemVersion": "13.0", "LSUIElement": True,
}
for key, value in expected.items():
    require(info.get(key) == value, f"Unexpected {key}: {info.get(key)!r}")
reason = info.get("NSAppleEventsUsageDescription", "")
require(all(word in reason for word in ("explicitly", "Terminal", "resume")),
        "Apple Events description must explain explicit Terminal session resume.")
require(not any("screen" in key.lower() or "inputmonitor" in key.lower() for key in info),
        "Unexpected Screen Recording/Input Monitoring metadata.")
print(command("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)), end="")

# Validate the sealed resources as well as their presence, without Cocoa/UI startup.
def png_size(data):
    require(data[:8] == b"\x89PNG\r\n\x1a\n", "Invalid PNG signature")
    offset, dimensions, image_data = 8, None, b""
    while offset + 12 <= len(data):
        length, tag = struct.unpack_from(">I4s", data, offset)
        end = offset + length + 12
        require(end <= len(data), "Truncated PNG chunk")
        payload = data[offset + 8:end - 4]
        require(zlib.crc32(tag + payload) == struct.unpack_from(">I", data, end - 4)[0], "Invalid PNG CRC")
        if dimensions is None:
            require(tag == b"IHDR" and length == 13, "Missing PNG IHDR")
            dimensions = struct.unpack_from(">II", payload)
        if tag == b"IDAT":
            image_data += payload
        if tag == b"IEND":
            require(length == 0 and end == len(data) and bool(image_data), "Invalid PNG image/end")
            try:
                require(bool(zlib.decompress(image_data)), "Empty PNG image")
            except zlib.error as error:
                sys.exit(f"Invalid PNG image data: {error}")
            return dimensions
        offset = end
    sys.exit("Missing PNG IEND")

resources = app / "Contents/Resources"
icon_path = resources / "PulseDeck.icns"
require(icon_path.is_file(), "Missing bundled PulseDeck.icns")
icon = icon_path.read_bytes()
require(len(icon) >= 8 and icon[:4] == b"icns" and struct.unpack_from(">I", icon, 4)[0] == len(icon),
        "Invalid ICNS header/length")
elements, offset = {}, 8
while offset + 8 <= len(icon):
    tag, length = struct.unpack_from(">4sI", icon, offset)
    require(length >= 8 and offset + length <= len(icon) and tag not in elements, "Invalid ICNS element")
    elements[tag] = icon[offset + 8:offset + length]
    offset += length
require(offset == len(icon), "Truncated ICNS element")
png_sizes = {b"ic11": 32, b"ic12": 64, b"ic07": 128, b"ic13": 256,
             b"ic08": 256, b"ic14": 512, b"ic09": 512, b"ic10": 1024}
require(set(png_sizes).issubset(elements), "Missing macOS icon representations")
for tag, size in png_sizes.items():
    require(png_size(elements[tag]) == (size, size), f"Invalid ICNS PNG size: {tag!r}")
for image, mask, size in ((b"is32", b"s8mk", 16), (b"il32", b"l8mk", 32)):
    if image in elements or mask in elements:
        require(image in elements and mask in elements and bool(elements[image]) and len(elements[mask]) == size * size,
                "Invalid legacy ICNS image/mask")
# SwiftPM toolchains differ: Command Line Tools nest bundle resources under Contents/Resources,
# while newer Xcode toolchains emit a flat bundle. Exactly one layout must be present.
bundle = resources / "PulseDeck_PulseDeckMac.bundle"
candidates = [path for path in (bundle / "Contents/Resources/PulseDeckAvatar.png", bundle / "PulseDeckAvatar.png") if path.is_file()]
require(len(candidates) == 1, "Missing bundled SwiftPM avatar" if not candidates else "Ambiguous bundled SwiftPM avatar")
avatar = candidates[0]
require(png_size(avatar.read_bytes()) == (1024, 1024), "Invalid bundled avatar dimensions")
print(f"Validated icon and SwiftPM avatar: {avatar}")

main = app / "Contents/MacOS/PulseDeck"
helper = app / "Contents/Helpers/pulsedeck-hook"
for binary in (helper, main):
    require(binary.is_file() and os.access(binary, os.X_OK), f"Missing executable: {binary}")
    print(command("/usr/bin/codesign", "--verify", "--deep", "--strict", str(binary)), end="")
    signature = command("/usr/bin/codesign", "-d", "--verbose=4", str(binary))
    require("Signature=adhoc" in signature, f"Expected local ad-hoc signature: {binary}")
    require("Timestamp=" not in signature, f"Unexpected signing timestamp: {binary}")
    print(signature, end="")
    entitlement_args = ("/usr/bin/codesign", "-d", "--entitlements", ":-", str(binary))
    entitlements = subprocess.run(entitlement_args, capture_output=True, timeout=30)
    entitlement_stderr = entitlements.stderr.decode(errors="replace")
    require(entitlements.returncode == 0,
            f"Command failed: {entitlement_args!r}\n{entitlements.stdout!r}\n{entitlement_stderr}")
    if entitlement_stderr:
        print(entitlement_stderr, file=sys.stderr, end="")
    # Empty stdout means no entitlements. Parse any nonempty XML or binary plist
    # without mixing in codesign diagnostics or ignoring malformed output.
    if entitlements.stdout:
        try:
            values = plistlib.loads(entitlements.stdout)
        except Exception as error:
            sys.exit(f"Malformed entitlements for {binary}: {error}")
        require(isinstance(values, dict) and not values,
                f"Unexpected entitlements for {binary}: {values!r}")
    print(command("/usr/bin/file", str(binary)), end="")
    require(command("/usr/bin/lipo", "-archs", str(binary)).strip() == "arm64",
            f"Expected arm64-only executable: {binary}")
    loads = command("/usr/bin/otool", "-l", str(binary))
    version = re.search(r"cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (?:1|macos)\s+minos ([\d.]+)\s+sdk ([\d.]+)", loads)
    require(version is not None, f"Missing macOS SDK load command: {binary}")
    require(tuple(map(int, version[1].split(".")))[:2] == (13, 0), f"Expected macOS 13.0 target: {version[1]}")
    require(int(version[2].split(".")[0]) >= 13, f"Unexpected SDK: {version[2]}")
    print(f"Deployment target {version[1]}; SDK {version[2]}")
    linked = command("/usr/bin/otool", "-L", str(binary))
    print(linked, end="")
    paths = [line.strip().split(" (compatibility version", 1)[0] for line in linked.splitlines()[1:] if line.strip()]
    paths += re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.+?) \(offset", loads)
    for path in paths:
        require(path.startswith(("/System/Library/", "/usr/lib/", "@executable_path/", "@loader_path/", "@rpath/")) or path in ("@executable_path", "@loader_path"),
                f"Nonportable dyld path: {path}")

# This entry point exits before NSApplication/services are created. No other
# application command is permitted here, even when private sensors are denied.
result = subprocess.run([str(main), "--diagnose"], capture_output=True, text=True, timeout=10)
require(result.returncode == 0, f"Headless diagnostic failed: {result.stderr}")
data = json.loads(result.stdout, parse_constant=lambda value: sys.exit(f"Invalid JSON number: {value}"))
require(isinstance(data, dict) and isinstance(data.get("timedOut"), bool), "Invalid diagnostic JSON envelope")
require(isinstance(data.get("os"), str) and data.get("chipAvailability") in ("available", "unavailable"),
        "Missing diagnostic OS/chip availability")
samples = data.get("samples")
require(isinstance(samples, list) and (len(samples) == 2 or (data["timedOut"] and len(samples) == 0)),
        "Expected two diagnostic samples, or an honest timeout")
counts = Counter()
fields = {"cpuPUsage", "cpuEUsage", "cpuPFrequencyMHz", "cpuEFrequencyMHz",
          "gpuUsage", "gpuFrequencyMHz", "cpuTemperatureC", "gpuTemperatureC"}
for sample in samples:
    require(isinstance(sample, dict) and isinstance(sample.get("sensors"), dict), "Invalid diagnostic sample")
    require(set(sample["sensors"]) == fields, "Missing private sensor diagnostic fields")
    for reading in [sample.get("cpuUsage"), *sample["sensors"].values()]:
        require(isinstance(reading, dict), "Invalid metric reading")
        availability = reading.get("availability")
        require(availability in ("available", "unavailable", "denied", "unsupported", "stale"),
                f"Invalid diagnostic availability: {availability!r}")
        require(isinstance(reading.get("source"), str) and reading["source"], "Missing metric provenance")
        value = reading.get("value")
        require((isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value))
                if availability == "available" else value is None,
                "Metric value contradicts availability")
        counts[availability] += 1
print("Raw headless diagnostic JSON:")
print(result.stdout, end="" if result.stdout.endswith("\n") else "\n")
if result.stderr:
    print(result.stderr, file=sys.stderr, end="")
print("Diagnostic availability: {}; timedOut={}".format(dict(counts), data["timedOut"]))
print("Denied/unavailable/unsupported readings are honest outcomes, not numeric sensor success.")
print(command("/usr/bin/shasum", "-a", "256", str(main), str(helper)), end="")
print(f"Verified local bundle: {app}")
' "$APP"
