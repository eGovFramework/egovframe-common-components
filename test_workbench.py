import json
import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import workbench as w


class LocalTests(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.root = root = Path(sandbox.name).resolve() / "테스트 저장소"
        root.mkdir()
        (root / "bin").mkdir()
        (root / "Brewfile.desktop").write_text('brew "herdr"\n')
        (root / "Brewfile").write_text('brew "mise"\n')
        brew = root / "bin/brew"
        brew.touch()
        for ctx in [patch.multiple(w, HOME=root, STATE=root/"state", BREW=brew,
                                   CELLAR=root/"Cellar", LINK=root/"bin/omp"),
                    patch.dict(os.environ, PATH=str(root / "bin") + ":/usr/bin:/bin")]:
            ctx.start()
            self.addCleanup(ctx.stop)

    def fake_brew(self, brew, op, *args, **kwargs):
        self.assertEqual(brew, w.BREW)
        link = self.root/"bin/herdr"
        if op == "uses":
            return ""
        if op == "uninstall":
            shutil.rmtree(w.CELLAR / "herdr")
            link.unlink()
        else:
            binary = w.CELLAR/"herdr"/op/"bin/herdr"
            binary.parent.mkdir(parents=True, exist_ok=True)
            binary.write_text("fixture")
            binary.chmod(0o755)
            link.unlink(missing_ok=True)
            link.symlink_to(binary)

    def test_lifecycle(self):
        with patch.object(w, "repo", return_value=self.root), patch.object(w, "run", self.fake_brew):
            for action in ["install", "update", "remove", "install", "remove"]:
                w.packages([action, "herdr"])
            with self.assertRaises(ValueError):
                w.packages(["remove", "herdr"])
            self.assertFalse(w.receipt("herdr").exists())

    def test_foreign_and_changed(self):
        link = self.root/"bin/herdr"
        link.touch(mode=0o755)
        for action in ["install", "update", "remove"]:
            with self.assertRaises(ValueError):
                w.change(self.root, action, "herdr")
        link.unlink()
        w.STATE.mkdir()
        with patch.object(w, "run", self.fake_brew):
            w.change(self.root, "install", "herdr")
            link.write_text("manual change")
            with self.assertRaises(ValueError):
                w.change(self.root, "remove", "herdr")
        self.assertEqual(link.read_text(), "manual change")

    def test_bad_inputs(self):
        with patch.object(w, "repo", return_value=self.root), patch.object(w, "run") as run:
            for args in [["install","../herdr"],["remove","--force"],["install","other"]]:
                with self.assertRaises(ValueError):
                    w.packages(args)
            with self.assertRaises(ValueError):
                w.workspace(["start","a;touch"])
            (self.root/"Brewfile.desktop").write_text('# brew "herdr"')
            with self.assertRaises(ValueError):
                w.packages(["install", "herdr"])
            run.assert_not_called()

    def test_interrupted(self):
        with patch.object(w, "repo", return_value=self.root), patch.object(w, "run", side_effect=ValueError):
            with self.assertRaises(ValueError):
                w.packages(["install","herdr"])
            self.assertFalse(w.receipt("herdr").exists())
            self.assertIn("failed", (w.STATE/"history.jsonl").read_text())

    def test_linked_task(self):
        def git(*args):
            subprocess.run(["git", "-C", self.root, *args], capture_output=True, check=True)
        git("init","-q","-b","main")
        (self.root/"scripts").mkdir()
        (self.root/"scripts/task").write_text("print(open('list.json').read())")
        (self.root/"tasks/_templates").mkdir(parents=True)
        (self.root/"tasks/_templates/.keep").touch()
        (self.root/"list.json").write_text('{"version":1,"tasks":[]}')
        git("add","scripts","tasks","list.json")
        git("-c","user.email=test@example.com","-c","user.name=T","commit","-qm","initial")
        other = self.root.parent / "작업"
        git("worktree","add","-b","sample",other)
        (other/"scripts/task").write_text("raise RuntimeError()")
        row = dict(id="2026-12-21-sample", status="active", type="basic", updated="2026-12-21")
        (other/"list.json").write_text(json.dumps(dict(version=1,tasks=[dict(row,title="private")])))
        self.assertEqual(w.list_tasks(self.root, False)["tasks"], [row])


if __name__ == "__main__":
    unittest.main()
