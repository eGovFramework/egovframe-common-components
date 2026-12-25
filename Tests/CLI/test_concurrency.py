"""Regression tests for macOS EAGAIN (Errno 35) while another installer is active."""
import os
import sys
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread, Event
import unittest
from unittest.mock import patch
import json
import ops
import workbench as w


class ConcurrentChanges(unittest.TestCase):
    def setUp(self):
        home=TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home=Path(home.name).resolve()
        paths=patch.object(w,"STATE",self.home/"Library/Application Support/MARU WorkBench/packages")
        paths.start()
        self.addCleanup(paths.stop)

    def test_cold_overview_does_not_initialize_package_or_operation_state(self):
        for args in (["plan","personal"],["busy"],["versions"]):
            subprocess.check_output([sys.executable,"-I",w.BASE/"ops.py",*args],
                                    timeout=5,env=dict(os.environ,HOME=str(self.home)))
        self.assertFalse(w.STATE.exists())
        self.assertFalse((w.STATE.parent/"operations").exists())

    def test_live_reader(self):
        with w.package_change():
            self.assertTrue(w.package_busy())
            def cli(*args):
                return json.loads(subprocess.check_output([sys.executable,"-I",w.BASE/"ops.py",*args],
                    timeout=5,env=dict(os.environ,HOME=str(self.home))))
            self.assertTrue(cli("busy")["changing"])
            plan=cli("plan","personal")
            self.assertTrue(plan["changing"])
            self.assertEqual(plan["token"],"")
            with self.assertRaisesRegex(ValueError,"다른 작업"):
                with w.package_change(timeout=0):
                    self.fail("second writer entered")
        self.assertFalse(cli("busy")["changing"])
        self.assertFalse(cli("plan","personal")["changing"])

    def test_writer_waits_then_rechecks(self):
        started,entered=Event(),Event()
        def writer():
            started.set()
            with w.package_change(timeout=2):
                entered.set()
        with w.package_change():
            t=Thread(target=writer)
            t.start()
            self.assertTrue(started.wait(1))
            self.assertFalse(entered.wait(0.1))
        t.join(3)
        self.assertTrue(entered.is_set())

    def test_lock_released_on_failure(self):
        with self.assertRaises(ValueError):
            with w.package_change():
                raise ValueError("fixture")
        self.assertFalse(w.package_busy())
        with patch.object(ops,"execute",side_effect=lambda args:w.package_busy()):
            self.assertTrue(ops.dispatch(["apply","personal","stale","install","proton-mail"]))
