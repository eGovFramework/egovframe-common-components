import pathlib
import re
import tempfile
import unittest

import forge_templates as ft


class ForgeTemplatesTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.repo = pathlib.Path(self._tmp.name) / "repo"
        self.repo.mkdir()
        self.outside = pathlib.Path(self._tmp.name) / "outside"
        self.outside.mkdir()

    def put(self, rel, data, base=None):
        p = (base or self.repo) / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data if isinstance(data, bytes) else data.encode("utf-8"))
        return p

    def by_path(self, **kw):
        return {t["path"]: t for t in ft.templates(self.repo, **kw)}

    def test_github_issue_templates(self):
        self.put(".github/ISSUE_TEMPLATE/bug.md", "---\nname: Bug\nabout: x\n---\nSteps here\n")
        self.put(".github/ISSUE_TEMPLATE/form.yml", "name: Form\nbody:\n  - type: input\n")
        self.put(".github/ISSUE_TEMPLATE/config.yml", "blank_issues_enabled: false\n")
        self.put(".github/ISSUE_TEMPLATE/bad.md", b"\xff\xfe\x00bad")
        got = self.by_path(github=True, review=False)
        self.assertEqual(set(got), {".github/ISSUE_TEMPLATE/bug.md", ".github/ISSUE_TEMPLATE/form.yml"})
        bug = got[".github/ISSUE_TEMPLATE/bug.md"]
        self.assertEqual(bug["body"].strip(), "Steps here")
        self.assertNotIn("name: Bug", bug["body"])
        self.assertTrue(bug["title"])
        form = got[".github/ISSUE_TEMPLATE/form.yml"]
        self.assertEqual(form["body"], "")
        self.assertRegex(form["advisory"], re.compile("[\uac00-\ud7a3]"))

    def test_scope_separation(self):
        self.put(".github/ISSUE_TEMPLATE/a.md", "GH issue")
        self.put(".github/pull_request_template.md", "GH PR")
        self.put(".gitlab/issue_templates/i.md", "GL issue")
        self.put(".gitlab/merge_request_templates/m.md", "GL MR")
        def bodies(**kw):
            return {t["path"]: t["body"].strip() for t in ft.templates(self.repo, **kw)}
        self.assertEqual(bodies(github=True, review=True), {".github/pull_request_template.md": "GH PR"})
        self.assertEqual(bodies(github=True, review=False), {".github/ISSUE_TEMPLATE/a.md": "GH issue"})
        self.assertEqual(bodies(github=False, review=True), {".gitlab/merge_request_templates/m.md": "GL MR"})
        self.assertEqual(bodies(github=False, review=False), {".gitlab/issue_templates/i.md": "GL issue"})

    def test_links_ignored(self):
        secret = self.put("secret.md", "SECRET", base=self.outside)
        self.put(".gitlab/issue_templates/real.md", "real")
        (self.repo / ".gitlab/issue_templates/link.md").symlink_to(secret)
        self.put("x/dir.md", "linked dir", base=self.outside)
        (self.repo / ".gitlab/merge_request_templates").symlink_to(self.outside / "x", target_is_directory=True)
        self.assertEqual(list(self.by_path(github=False, review=True)), [])
        self.assertEqual(list(self.by_path(github=False, review=False)), [".gitlab/issue_templates/real.md"])

    def test_identity_changes_with_mutation(self):
        p = self.put(".github/pull_request_template.md", "one")
        self.put(".gitlab/merge_request_templates/pull_request_template.md", "one")
        first = ft.templates(self.repo, github=True, review=True)[0]
        self.assertEqual(first, ft.templates(self.repo, github=True, review=True)[0])
        other = ft.templates(self.repo, github=False, review=True)[0]
        self.assertNotEqual(first["id"], other["id"])
        p.write_text("two", encoding="utf-8")
        second = ft.templates(self.repo, github=True, review=True)[0]
        self.assertEqual(second["body"].strip(), "two")
        self.assertNotEqual(first["id"], second["id"])

    def test_malicious_markdown_is_inert(self):
        marker = self.outside / "pwned"
        text = f"<script>alert(1)</script>\n[x](file://{marker})\n`touch {marker}`\n$(touch {marker})\n"
        self.put(".github/pull_request_template.md", text)
        got = ft.templates(self.repo, github=True, review=True)
        self.assertEqual(len(got), 1)
        self.assertEqual(got[0]["body"].strip(), text.strip())
        self.assertFalse(marker.exists())
