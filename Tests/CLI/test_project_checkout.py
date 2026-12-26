import os
import pathlib
import subprocess
import tempfile
import unittest

import project_check


class TokenTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = pathlib.Path(tmp.name).resolve()
        home = self.root / "home"
        home.mkdir()
        self.env = {
            "PATH": os.environ.get("PATH", os.defpath),
            "HOME": str(home),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_AUTHOR_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "test@example.invalid",
        }
        self.main = self.root / "main"
        self.linked = self.root / "linked"
        self.main.mkdir()
        self.git(self.main, "init", "-q")
        self.git(self.main, "symbolic-ref", "HEAD", "refs/heads/main")
        tree = self.git(self.main, "mktree", input="")
        self.tree = tree
        self.c1 = self.git(self.main, "commit-tree", tree, "-m", "c1")
        for b in ("main", "other", "third"):
            self.git(self.main, "update-ref", "refs/heads/" + b, self.c1)
        self.git(self.main, "worktree", "add", "-q", str(self.linked), "other")
        for d in (self.main, self.linked):
            (d / "package.json").write_text('{"scripts":{"test":"echo ok"}}')
            (d / "package-lock.json").write_text("{}")

    def git(self, cwd, *args, input=None):
        r = subprocess.run(
            ["git", "-c", "core.hooksPath=" + os.devnull, *args],
            cwd=cwd, env=self.env, input=input, text=True,
            capture_output=True, check=True)
        return r.stdout.strip()

    def tokens(self, repo):
        cmds = project_check.inspect(repo, {})["commands"]
        self.assertTrue(cmds)
        return {c["id"]: c["token"] for c in cmds}

    def assertAllChanged(self, a, b):
        self.assertEqual(a.keys(), b.keys())
        self.assertTrue(all(a[k] != b[k] for k in a))

    def test_new_head_same_manifests(self):
        before = self.tokens(self.main)
        c2 = self.git(self.main, "commit-tree", self.tree, "-p", self.c1, "-m", "c2")
        self.git(self.main, "update-ref", "refs/heads/main", c2)
        self.assertAllChanged(before, self.tokens(self.main))

    def test_linked_checkout_other_branch_same_commit(self):
        before = self.tokens(self.linked)
        self.git(self.linked, "checkout", "-q", "third")
        self.assertAllChanged(before, self.tokens(self.linked))



    def test_linked_branch_advances_with_identical_files(self):
        before = self.tokens(self.linked)
        c2 = self.git(self.main, "commit-tree", self.tree, "-p", self.c1, "-m", "c2")
        self.git(self.main, "update-ref", "refs/heads/other", c2)
        self.assertAllChanged(before, self.tokens(self.linked))

    def test_unrelated_checkout_is_not_authorized(self):
        (self.linked / ".git").write_text("gitdir: " + str(self.main / ".git") + "\n")
        self.assertFalse(project_check.inspect(self.linked, {})["commands"])
