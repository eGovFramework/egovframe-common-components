import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import lab_inference as lab


class InferenceSafety(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.file = Path(directory.name) / "profile.json"
        location = patch.object(lab.ai.splash_auth, "FILE", self.file)
        location.start()
        self.addCleanup(location.stop)

    def profile(self, **changes):
        data = dict(node="registered-node", host="brain", ip="100.64.0.11", alias="192.168.5.11",
                    name="brain", fp="client", hostfp="host", user="owner")
        data.update(changes)
        self.file.write_text(json.dumps(data))
        self.file.chmod(0o600)

    def test_approval_invalidated_by_address_or_peer_change_before_any_io(self):
        self.profile()
        with patch.object(lab.ai, "allowed", side_effect=AssertionError), \
             patch.object(lab.ai, "key", side_effect=AssertionError), \
             patch.object(lab.ai, "listing", side_effect=AssertionError):
            approved = lab.target("brain")
            self.assertNotIn("100.64.0.11", approved)
            self.assertNotIn("registered-node", approved)
            for changes in (dict(ip="100.64.0.22"), dict(node="other"), dict(host="other")):
                self.profile(**changes)
                with self.assertRaisesRegex(ValueError, "다시 승인"):
                    with lab.open_model("brain", approved):
                        self.fail("stale approval accepted")

    def test_unregistered_or_invalid_brain_never_selects_apple(self):
        with patch.object(lab.subprocess, "Popen", side_effect=AssertionError):
            for device in ("brain", "remote"):
                with self.assertRaises(ValueError):
                    with lab.open_model(device):
                        self.fail("unexpected fallback")
            self.profile(ip="private-profile-value")
            with self.assertRaises(ValueError) as failure:
                lab.target("brain")
            self.assertNotIn("private-profile-value", str(failure.exception))
            self.assertNotEqual(lab.target("apple"), "")

    def test_public_profile_denied_before_keychain_or_connection(self):
        self.profile()
        with patch.object(lab.ai.network, "read_profile", return_value=("public", {"valid": True})), \
             patch.object(lab.ai, "key", side_effect=AssertionError), \
             patch.object(lab.ai, "listing", side_effect=AssertionError), \
             self.assertRaisesRegex(ValueError, "개인 프로필"):
            with lab.open_model("brain"):
                self.fail("public profile accepted")

    def test_missing_apple_helper_never_opens_brain(self):
        with patch.object(lab, "HELPER", self.file), \
             patch.object(lab.ai.splash_auth, "profile", side_effect=AssertionError), \
             self.assertRaisesRegex(ValueError, "도우미"):
            with lab.open_model("apple"):
                self.fail("missing helper accepted")

    def test_rejects_invalid_measurements(self):
        for count, ms in ((True, 1), (-1, 1), (3.5, 1), (None, float("nan")), (None, -1)):
            with self.assertRaises(ValueError):
                lab._result("text", count, ms)
