"""Tako — Signing changes must not invalidate the pinned session runtime.

Copyright (c) 2026 Alexander Panasenko
Contact: alex@prod.codes
Author: https://prod.codes/about/
Project: https://github.com/alex09x/tako
SPDX-License-Identifier: MIT
"""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from macapp_signing import candidate_source, sign_bundle, verify_runtime_pin, verify_source_checkout


class SigningTests(unittest.TestCase):
    def test_privacy_metadata_has_purposes_and_only_requested_capabilities(self):
        from macapp_privacy import ENTITLEMENTS, PRIVACY_USAGE_DESCRIPTIONS

        for key in ("NSMicrophoneUsageDescription",
                    "NSAudioCaptureUsageDescription", "NSLocalNetworkUsageDescription",
                    "NSAppleEventsUsageDescription", "NSDocumentsFolderUsageDescription"):
            self.assertTrue(PRIVACY_USAGE_DESCRIPTIONS[key].strip())
        entitlements = plistlib.loads(ENTITLEMENTS.read_bytes())
        self.assertEqual(entitlements, {
            "com.apple.security.device.audio-input": True,
            "com.apple.security.automation.apple-events": True,
            "com.apple.security.application-groups": ["284V2M3LN9.com.tako-core.terminal.sounds"],
        })
        self.assertNotIn("NSCameraUsageDescription", PRIVACY_USAGE_DESCRIPTIONS)

    def setUp(self):
        self.root = tempfile.TemporaryDirectory()
        self.addCleanup(self.root.cleanup)
        self.app = Path(self.root.name) / "Tako.app"
        for relative in ["Contents/MacOS/Tako", "Contents/MacOS/takoctl", "Contents/Helpers/tako-session"]:
            path = self.app / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"unsigned fixture")
            path.chmod(0o755)
        self.helper = self.app / "Contents/Helpers/tako-session"
        self.manifest = self.app / "Contents/Resources/session-runtime.json"
        self.manifest.parent.mkdir(parents=True)
        # A candidate as built: the manifest records the helper it ships.
        self.original = {"path": "Contents/Helpers/tako-session",
                         "sha256": hashlib.sha256(b"unsigned fixture").hexdigest(), "guardedProtocol": 3,
                         "commit": "source fixture", "future_metadata": {"keep": True}}
        self.manifest.write_text(json.dumps(self.original))

    def test_resigning_refreshes_runtime_digest_before_outer_signature(self):
        calls = []

        def signer(args, **kwargs):
            calls.append(args)
            if "--force" in args:
                target = Path(args[-1])
                self.assertNotIn("--deep", args)
                if target == self.app:
                    current = json.loads(self.manifest.read_text())
                    self.assertEqual(current["sha256"], hashlib.sha256(self.helper.read_bytes()).hexdigest())
                    self.assertNotEqual(current["sha256"], self.original["sha256"])
                else:
                    target.write_bytes(target.read_bytes() + b" signed fixture")
            return subprocess.CompletedProcess(args, 0, "", "")

        digest = sign_bundle(self.app, "Developer ID Application: Test fixture", runner=signer)
        current = json.loads(self.manifest.read_text())
        self.assertEqual(digest, hashlib.sha256(self.helper.read_bytes()).hexdigest())
        self.assertEqual({k: v for k, v in current.items() if k != "sha256"},
                         {k: v for k, v in self.original.items() if k != "sha256"})
        self.assertEqual([Path(c[-1]).name for c in calls if "--force" in c], ["tako-session", "takoctl", "Tako.app"])
        self.assertIn("--verify", calls[-1])
        outer = next(c for c in calls if "--force" in c and Path(c[-1]) == self.app)
        self.assertIn("--entitlements", outer)
        self.assertTrue(all("--entitlements" not in c for c in calls if Path(c[-1]).name in ("tako-session", "takoctl")))

    def test_invalid_manifest_path_and_linked_helper_are_refused_before_signing(self):
        calls = []
        self.manifest.write_text(json.dumps({**self.original, "path": "../../outside"}))
        with self.assertRaises(ValueError):
            sign_bundle(self.app, "-", runner=lambda *a, **k: calls.append(a))
        self.assertEqual(calls, [])
        self.manifest.write_text(json.dumps(self.original))
        outside = Path(self.root.name) / "outside"
        outside.write_bytes(b"must stay unchanged")
        self.helper.unlink()
        self.helper.symlink_to(outside)
        with self.assertRaises(ValueError):
            sign_bundle(self.app, "-", runner=lambda *a, **k: calls.append(a))
        self.assertEqual(outside.read_bytes(), b"must stay unchanged")
        self.assertEqual(calls, [])

    def test_runtime_absence_is_valid_but_partial_runtime_is_not(self):
        self.helper.unlink()
        with self.assertRaises(ValueError):
            sign_bundle(self.app, "-", runner=lambda *a, **k: self.fail("must refuse before signing"))
        self.manifest.unlink()
        calls = []
        sign_bundle(self.app, "-", runner=lambda a, **k: calls.append(a))
        self.assertEqual(len(calls), 3)
        self.assertTrue(all("--timestamp" not in a for a in calls))

    def test_parent_directory_links_cannot_redirect_signing_outside_the_bundle(self):
        outside = Path(self.root.name) / "outside-helper"
        outside.mkdir()
        (outside / "tako-session").write_bytes(b"outside fixture")
        self.helper.unlink()
        self.helper.parent.rmdir()
        self.helper.parent.symlink_to(outside)
        with self.assertRaises(ValueError):
            sign_bundle(self.app, "-", runner=lambda *a, **k: self.fail("outside signing is forbidden"))
        self.assertEqual((outside / "tako-session").read_bytes(), b"outside fixture")

    def test_signer_failure_does_not_seal_or_publish_a_partial_candidate(self):
        calls = []

        def failing(args, **kwargs):
            calls.append(args)
            raise subprocess.CalledProcessError(1, args, stderr="fixture signer failed")

        with self.assertRaises(subprocess.CalledProcessError):
            sign_bundle(self.app, "-", runner=failing)
        self.assertEqual(len(calls), 1)
        self.assertEqual(json.loads(self.manifest.read_text()), self.original)

    def test_cli_refuses_an_installed_app_before_using_a_certificate(self):
        result = subprocess.run([sys.executable, str(Path(__file__).with_name("sign-macapp.py")),
                                 "--app", "/Applications/Tako.app"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn("not an installed application", result.stderr)

    def test_cli_without_a_developer_id_never_attempts_signing(self):
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "com.tako-core.terminal", "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "1"}))
        spec = importlib.util.spec_from_file_location("tako_sign_candidate", Path(__file__).with_name("sign-macapp.py"))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with mock.patch.object(sys, "argv", ["sign-macapp.py", "--app", str(self.app)]), \
             mock.patch.dict(os.environ, {"TAKO_CODESIGN_IDENTITY": ""}), \
             mock.patch.object(module.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "0 valid identities", "")), \
             mock.patch.object(module, "sign_bundle") as sign:
            with self.assertRaises(SystemExit) as failure:
                module.main()
            self.assertEqual(failure.exception.code, 2)
            sign.assert_not_called()

    def test_candidate_metadata_cannot_substitute_another_source_or_build(self):
        source = "a" * 40
        info = {"TakoSourceCommit": source, "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42"}
        metadata = Path(self.root.name) / "candidate.json"
        record = {"source_sha": source, "version": "1.2.3", "build": "42"}
        metadata.write_text(json.dumps(record))
        self.assertEqual(candidate_source(info, metadata), source)
        for field, value in [("source_sha", "b" * 40), ("version", "9.9.9"), ("build", "99")]:
            metadata.write_text(json.dumps({**record, field: value}))
            with self.assertRaises(ValueError):
                candidate_source(info, metadata)

    def test_notarization_refuses_mismatched_or_dirty_sbom_source(self):
        source = "a" * 40

        def wrong_head(args, **kwargs):
            return subprocess.CompletedProcess(args, 0, "b" * 40, "")

        with self.assertRaises(ValueError):
            verify_source_checkout(source, self.root.name, runner=wrong_head)

        def dirty(args, **kwargs):
            return subprocess.CompletedProcess(args, 0, source if args[1] == "rev-parse" else " M swift/Package.resolved", "")

        with self.assertRaises(ValueError):
            verify_source_checkout(source, self.root.name, runner=dirty)

        def clean(args, **kwargs):
            return subprocess.CompletedProcess(args, 0, source if args[1] == "rev-parse" else "", "")

        verify_source_checkout(source, self.root.name, runner=clean)

        seen = []

        def record(args, **kwargs):
            seen.append(args)
            return clean(args, **kwargs)

        verify_source_checkout(source, self.root.name, runner=record)
        self.assertIn("packaging/session-runtime.json", seen[-1], "an edited runtime pin is a local edit too")

    def test_a_candidate_bundles_the_runtime_its_commit_pins(self):
        checkout = Path(self.root.name) / "checkout"
        (checkout / "packaging").mkdir(parents=True)
        pin = {"name": "tako-session", "version": "0.1.0", "commit": "c" * 40, "tag": "session-v0.1.0",
               "guardedProtocol": 3}
        asset = {"asset": "tako-session-macos-arm64", "sha256": "e" * 64}
        (checkout / "packaging/session-runtime.json").write_text(
            json.dumps({**pin, "executables": {"macos-arm64": asset}}))
        bundled = {**pin, "asset": asset["asset"], "assetSha256": asset["sha256"],
                   "path": "Contents/Helpers/tako-session", "sha256": hashlib.sha256(self.helper.read_bytes()).hexdigest()}
        self.manifest.write_text(json.dumps(bundled))
        verify_runtime_pin(self.app, checkout)
        original = self.helper.read_bytes()
        self.helper.write_bytes(b"a helper swapped in afterwards")
        with self.assertRaisesRegex(ValueError, "not the file its manifest records"):
            verify_runtime_pin(self.app, checkout)
        self.helper.write_bytes(original)
        self.helper.chmod(0o644)
        with self.assertRaisesRegex(ValueError, "not executable"):
            verify_runtime_pin(self.app, checkout)
        self.helper.chmod(0o755)
        self.manifest.write_text(json.dumps({**bundled, "guardedProtocol": 3.0}))
        with self.assertRaisesRegex(ValueError, "runtime's guardedProtocol"):
            verify_runtime_pin(self.app, checkout)
        self.manifest.write_text("[]")
        with self.assertRaisesRegex(ValueError, "not a JSON object"):
            verify_runtime_pin(self.app, checkout)
        for key, value in [("version", "0.0.9"), ("commit", "d" * 40), ("tag", "session-v0.0.9"),
                           ("guardedProtocol", 0), ("asset", "other-asset"), ("assetSha256", "f" * 64)]:
            self.manifest.write_text(json.dumps({**bundled, key: value}))
            with self.assertRaisesRegex(ValueError, f"runtime's {key}"):
                verify_runtime_pin(self.app, checkout)
        self.manifest.write_text(json.dumps(bundled))
        self.helper.unlink()
        self.helper.symlink_to(self.app / "Contents/MacOS/takoctl")
        with self.assertRaisesRegex(ValueError, "linked runtime executable"):
            verify_runtime_pin(self.app, checkout)
        self.helper.unlink()
        self.helper.write_bytes(original)
        self.helper.chmod(0o755)
        self.manifest.unlink()
        with self.assertRaisesRegex(ValueError, "must bundle the session runtime"):
            verify_runtime_pin(self.app, checkout)


if __name__ == "__main__":
    unittest.main()
