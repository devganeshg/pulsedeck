#!/usr/bin/env python3
"""Local packaging checks; never install the bundle or launch its UI."""
import contextlib
import io
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import struct
import zlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
APP = Path(sys.argv.pop(1)) if len(sys.argv) > 1 else ROOT / "dist/PulseDeck.app"


RESOURCE_BUNDLE = "PulseDeck_PulseDeckMac.bundle"
AVATAR = "Sources/PulseDeckMac/Resources/PulseDeckAvatar.png"


def bundled_avatar(app):
    """SwiftPM toolchains emit nested (Contents/Resources) or flat resource bundles; exactly one must exist."""
    bundle = app / "Contents/Resources" / RESOURCE_BUNDLE
    found = [p for p in (bundle / "Contents/Resources/PulseDeckAvatar.png", bundle / "PulseDeckAvatar.png") if p.is_file()]
    if len(found) != 1:
        raise AssertionError(f"Expected exactly one bundled avatar, found {len(found)}")
    return found[0]


def png_size(data):
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("Invalid PNG signature")
    offset, dimensions, image_data = 8, None, b""
    while offset + 12 <= len(data):
        length, tag = struct.unpack_from(">I4s", data, offset)
        end = offset + length + 12
        if end > len(data):
            raise ValueError("Truncated PNG chunk")
        payload = data[offset + 8:end - 4]
        if zlib.crc32(tag + payload) != struct.unpack_from(">I", data, end - 4)[0]:
            raise ValueError("Invalid PNG CRC")
        if dimensions is None:
            if tag != b"IHDR" or length != 13:
                raise ValueError("Missing PNG IHDR")
            dimensions = struct.unpack_from(">II", payload)
        if tag == b"IDAT":
            image_data += payload
        if tag == b"IEND":
            if length or end != len(data) or not image_data or not zlib.decompress(image_data):
                raise ValueError("Invalid PNG image/end")
            return dimensions
        offset = end
    raise ValueError("Missing PNG IEND")


def icon_elements(data):
    if data[:4] != b"icns" or len(data) < 8 or struct.unpack_from(">I", data, 4)[0] != len(data):
        raise ValueError("Invalid ICNS header/length")
    elements, offset = {}, 8
    while offset + 8 <= len(data):
        tag, length = struct.unpack_from(">4sI", data, offset)
        if length < 8 or offset + length > len(data) or tag in elements:
            raise ValueError("Invalid ICNS element")
        elements[tag] = data[offset + 8:offset + length]
        offset += length
    if offset != len(data):
        raise ValueError("Truncated ICNS element")
    return elements


class PackagingTests(unittest.TestCase):
    def assert_valid_icon(self, path):
        elements = icon_elements(path.read_bytes())
        png_sizes = {b"ic11": 32, b"ic12": 64, b"ic07": 128, b"ic13": 256,
                     b"ic08": 256, b"ic14": 512, b"ic09": 512, b"ic10": 1024}
        self.assertTrue(set(png_sizes).issubset(elements), "all modern macOS icon representations are required")
        for tag, size in png_sizes.items():
            self.assertEqual(png_size(elements[tag]), (size, size))
        for image, mask, size in ((b"is32", b"s8mk", 16), (b"il32", b"l8mk", 32)):
            if image in elements or mask in elements:
                self.assertIn(image, elements)
                self.assertIn(mask, elements)
                self.assertTrue(elements[image])
                self.assertEqual(len(elements[mask]), size * size)

    def test_source_icon_contains_all_ten_macos_representations(self):
        self.assert_valid_icon(ROOT / "Packaging/PulseDeck.icns")

    def test_source_avatar_is_relocated_swiftpm_resource(self):
        self.assertTrue((ROOT / AVATAR).is_file(), "avatar must be relocated into the Mac target")
        self.assertEqual(png_size((ROOT / AVATAR).read_bytes()), (1024, 1024))
        self.assertFalse((ROOT / "Packaging/PulseDeckAvatar.png").exists(), "only the relocated copy should remain")

    def test_bundle_icon_is_valid_and_matches_source(self):
        icon = APP / "Contents/Resources/PulseDeck.icns"
        self.assertTrue(icon.is_file(), "bundle must contain the macOS icon")
        self.assert_valid_icon(icon)
        self.assertEqual(icon.read_bytes(), (ROOT / "Packaging/PulseDeck.icns").read_bytes())

    def test_bundle_avatar_is_valid_and_matches_swiftpm_resource(self):
        bundle = APP / "Contents/Resources" / RESOURCE_BUNDLE
        self.assertTrue(bundle.is_dir(), "compiled SwiftPM bundle must be copied into app Resources")
        avatar = bundled_avatar(APP)
        self.assertTrue(avatar.is_file(), "SwiftPM resource must retain its copied name")
        self.assertEqual(png_size(avatar.read_bytes()), (1024, 1024))
        self.assertEqual(avatar.read_bytes(), (ROOT / AVATAR).read_bytes())

    def test_source_plist_branding_preserves_app_identity(self):
        with (ROOT / "Packaging/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        for key, value in {
            "CFBundleName": "PulseDeck", "CFBundleDisplayName": "PulseDeck",
            "CFBundleExecutable": "PulseDeck", "CFBundleIdentifier": "local.pulsedeck.app",
            "CFBundleIconFile": "PulseDeck",
        }.items():
            with self.subTest(key=key):
                self.assertEqual(info.get(key), value)

    def test_bundle_layout_and_metadata(self):
        self.assertTrue((APP / "Contents/MacOS/PulseDeck").is_file())
        self.assertTrue((APP / "Contents/Helpers/pulsedeck-hook").is_file())
        with (APP / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        for key, value in {
            "CFBundleIdentifier": "local.pulsedeck.app",
            "CFBundleExecutable": "PulseDeck", "CFBundleName": "PulseDeck", "CFBundleDisplayName": "PulseDeck",
            "CFBundleIconFile": "PulseDeck",
            "CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "100",
            "LSMinimumSystemVersion": "13.0", "LSUIElement": True,
        }.items():
            self.assertEqual(info[key], value)
        self.assertIn("explicitly", info["NSAppleEventsUsageDescription"])
        self.assertIn("Terminal", info["NSAppleEventsUsageDescription"])

    def test_shell_syntax(self):
        for script in ("build-app.sh", "verify-app.sh"):
            subprocess.run(["/bin/bash", "-n", str(ROOT / "scripts" / script)], check=True)

    def refuse_build(self, path, cwd):
        result = subprocess.run([str(ROOT / "scripts/build-app.sh"), str(path)],
                                cwd=cwd, capture_output=True, text=True, timeout=10)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("Logs and compiler caches:", result.stdout)
        return result.stdout + result.stderr

    def test_existing_app_is_never_overwritten_from_another_cwd(self):
        with tempfile.TemporaryDirectory(prefix="pulsedeck packaging ", dir=Path(os.environ["TMPDIR"]).resolve()) as root:
            before = (APP / "Contents/Info.plist").read_bytes()
            self.assertIn("Refusing existing output", self.refuse_build(APP, root))
            self.assertEqual((APP / "Contents/Info.plist").read_bytes(), before)

    def test_existing_directory_and_dangling_symlinks_are_refused(self):
        with tempfile.TemporaryDirectory(prefix="pulsedeck packaging ", dir=Path(os.environ["TMPDIR"]).resolve()) as root:
            root = Path(root)
            output = root / "Occupied.app"
            output.mkdir()
            sentinel = output / "keep.txt"
            sentinel.write_text("untouched")
            self.assertIn("Refusing existing output", self.refuse_build(output, root))
            self.assertEqual(sentinel.read_text(), "untouched")
            link = root / "Dangling.app"
            link.symlink_to(root / "absent")
            self.assertIn("Refusing symlink", self.refuse_build(link, root))
            parent_link = root / "linked parent"
            parent_link.symlink_to(root, target_is_directory=True)
            self.assertIn("Refusing symlink", self.refuse_build(parent_link / "New.app", root))
            self.assertFalse((root / "New.app").exists())

    def test_relative_output_and_missing_custom_parent_are_refused(self):
        with tempfile.TemporaryDirectory(prefix="pulsedeck packaging ", dir=Path(os.environ["TMPDIR"]).resolve()) as root:
            self.assertIn("absolute .app path", self.refuse_build("Relative.app", root))
            self.assertIn("parent must already", self.refuse_build(Path(root) / "absent/New.app", root))
            self.assertFalse((Path(root) / "absent").exists())

    def test_verifier_accepts_signed_bundle_from_another_cwd(self):
        with tempfile.TemporaryDirectory(prefix="pulsedeck packaging ", dir=Path(os.environ["TMPDIR"]).resolve()) as root:
            subprocess.run([str(ROOT / "scripts/verify-app.sh"), str(APP)],
                           cwd=root, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)

    def verifier_with_entitlements(self, binary, payload, returncode=0):
        # Exercise the actual embedded verifier; only entitlement output is synthetic.
        script = ROOT / "scripts/verify-app.sh"
        words = shlex.split(script.read_text())
        source = words[words.index("-c") + 1]
        real_run = subprocess.run

        def run(args, **kwargs):
            if args[0] == "/usr/bin/codesign" and "--entitlements" in args and args[-1] == str(binary):
                stdout = payload
                stderr = b"Executable=fixture\nwarning: entitlement display diagnostic\n"
                if kwargs.get("text"):
                    stdout, stderr = stdout.decode("latin1"), stderr.decode()
                return subprocess.CompletedProcess(args, returncode, stdout, stderr)
            return real_run(args, **kwargs)

        output = io.StringIO()
        with mock.patch.object(subprocess, "run", side_effect=run), \
                mock.patch.object(sys, "argv", [str(script), str(APP)]), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            try:
                exec(compile(source, str(script), "exec"), {"__name__": "__main__"})
            except SystemExit as error:
                return error.code, output.getvalue() + str(error.code)
        return 0, output.getvalue()

    def test_entitlements_stdout_must_be_empty_or_an_empty_plist_dictionary(self):
        cases = [("no entitlements", b"", None)]
        for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            for values in ({}, {"com.apple.security.get-task-allow": True}, [], False):
                cases.append((f"{fmt} {values!r}", plistlib.dumps(values, fmt=fmt),
                              None if values == {} else "Unexpected entitlements"))
        cases.extend((name, payload, "Malformed entitlements") for name, payload in (
            ("garbage", b"not a plist"), ("whitespace", b" \n"),
            ("truncated XML", b"<?xml version=\"1.0\"?><plist><dict>"),
            ("trailing diagnostic", plistlib.dumps({}) + b"warning: not plist data"),
        ))
        for binary in (APP / "Contents/Helpers/pulsedeck-hook", APP / "Contents/MacOS/PulseDeck"):
            for name, payload, reason in cases:
                with self.subTest(binary=binary.name, output=name):
                    status, output = self.verifier_with_entitlements(binary, payload)
                    if reason is None:
                        self.assertEqual(status, 0, output)
                    else:
                        self.assertNotEqual(status, 0, output)
                        self.assertIn(reason, output)

    def test_entitlements_command_failure_is_not_treated_as_empty_output(self):
        for binary in (APP / "Contents/Helpers/pulsedeck-hook", APP / "Contents/MacOS/PulseDeck"):
            with self.subTest(binary=binary.name):
                status, output = self.verifier_with_entitlements(binary, b"", returncode=1)
                self.assertNotEqual(status, 0, output)
                self.assertIn("Command failed: ('/usr/bin/codesign', '-d', '--entitlements'", output)
                self.assertIn("entitlement display diagnostic", output)

    def assert_verifier_rejects_tampering(self, relative_path):
        with tempfile.TemporaryDirectory(prefix="pulsedeck packaging ", dir=Path(os.environ["TMPDIR"]).resolve()) as root:
            copy = Path(root) / "Tampered PulseDeck.app"
            shutil.copytree(APP, copy)
            path = copy / relative_path
            if path.suffix == ".plist":
                info = plistlib.loads(path.read_bytes())
                info["PackagingTamperRegression"] = True
                path.write_bytes(plistlib.dumps(info))
            else:
                with path.open("ab") as stream:
                    stream.write(b"tampered")
            result = subprocess.run([str(ROOT / "scripts/verify-app.sh"), str(copy)],
                                    cwd=root, capture_output=True, text=True, timeout=30)
            output = result.stdout + result.stderr
            self.assertNotEqual(result.returncode, 0, output)
            self.assertIn("Command failed: ('/usr/bin/codesign', '--verify'", output)

    def test_verifier_rejects_tampered_helper(self):
        self.assert_verifier_rejects_tampering("Contents/Helpers/pulsedeck-hook")

    def test_verifier_rejects_tampered_main(self):
        self.assert_verifier_rejects_tampering("Contents/MacOS/PulseDeck")

    def test_verifier_rejects_tampered_info_plist(self):
        self.assert_verifier_rejects_tampering("Contents/Info.plist")

    def test_verifier_rejects_tampered_icon(self):
        self.assert_verifier_rejects_tampering("Contents/Resources/PulseDeck.icns")

    def test_verifier_rejects_tampered_avatar(self):
        self.assert_verifier_rejects_tampering(str(bundled_avatar(APP).relative_to(APP)))


if __name__ == "__main__":
    unittest.main()
