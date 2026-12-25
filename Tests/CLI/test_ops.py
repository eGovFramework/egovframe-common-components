import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import ops as o


class SigningTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.app = self.home / "MARU WorkBench.app"
        self.helpers = self.app / "Contents/Helpers"
        self.helpers.mkdir(parents=True)
        for name in ("MaruLabRunner", "MaruKeyStore", "MaruDocPDF", "MaruNextTask"):
            (self.helpers / name).touch(mode=0o700)

    def test_preflight_rejects_missing_or_replaced_certificate_and_overrides(self):
        with patch.dict(o.os.environ, HOME=str(self.home), MARU_SIGN_IDENTITY=""):
            cert = self.home / "Library/Application Support/MARU WorkBench/signing/personal.cer"
            with self.assertRaisesRegex(ValueError, "personal.cer"):
                o.signing.require_personal_key()
            cert.parent.mkdir(parents=True)
            cert.write_bytes(b"another certificate")
            with self.assertRaisesRegex(ValueError, "personal.cer"):
                o.signing.require_personal_key()
            with patch.dict(o.os.environ, MARU_SIGN_IDENTITY="-"):
                with self.assertRaisesRegex(ValueError, "MARU_SIGN_IDENTITY"):
                    o.signing.require_personal_key()

    def test_rejects_changed_leaf_requirement_and_mixed_helper(self):
        valid = (o.signing._LEAF, o.signing._REQUIREMENT)
        for bad in [(None, ""), ("other", valid[1]), (valid[0], "designated => true")]:
            with self.subTest(identity=bad), patch.object(o.signing, "_identity", return_value=bad):
                with self.assertRaisesRegex(ValueError, "앱 식별 조건"):
                    o.signing.verify_release(self.app)
        for helper in self.helpers.iterdir():
            def identity(path):
                return ("other", "") if path == helper else valid
            with self.subTest(helper=helper.name), patch.object(o.signing, "_identity", identity):
                with self.assertRaisesRegex(ValueError, helper.name):
                    o.signing.verify_release(self.app)

    def test_deploy_preserves_install_when_staged_or_final_identity_changes(self):
        info = dict(CFBundleIdentifier="local.maru.workbench", CFBundleExecutable="MaruWorkbench",
                    CFBundleVersion="1")
        (self.app / "Contents/Info.plist").write_bytes(o.plistlib.dumps(info))
        original = self.app.stat().st_ino

        def run(command, *args):
            if command == "/usr/bin/ditto":
                o.shutil.copytree(self.app, args[-1])

        for fail_after_swap in (False, True):
            def identity(path):
                if path.name == self.app.name and path.stat().st_ino != original and (
                        not fail_after_swap or path == self.app):
                    return None, ""
                return o.signing._LEAF, o.signing._REQUIREMENT

            with self.subTest(after_swap=fail_after_swap), patch.multiple(o, APP=self.app, ROOT=self.home), \
                    patch.object(o, "repository", return_value=(self.home, dict(head="abc", build=True))), \
                    patch.object(o, "git"), patch.object(o.w, "run", run), \
                    patch.object(o.signing, "require_personal_key"), patch.object(o.signing, "_identity", identity):
                with self.assertRaisesRegex(ValueError, "앱 식별 조건"):
                    o.deploy("abc")
                self.assertEqual(self.app.stat().st_ino, original)
                self.assertEqual(o.execute(["versions"]), [])

    def test_older_install_may_lack_new_helper_but_update_must_include_it(self):
        (self.helpers / "MaruNextTask").unlink()
        with patch.object(o.signing, "_identity", return_value=(None, "")):
            o.signing.verify_release(self.app, installed=True)
            with self.assertRaisesRegex(ValueError, "앱 식별 조건"):
                o.signing.verify_release(self.app)
        with patch.object(o.signing, "_identity", return_value=(o.signing._LEAF, o.signing._REQUIREMENT)):
            o.signing.verify_release(self.app, installed=True)
            with self.assertRaisesRegex(ValueError, "헬퍼 구성"):
                o.signing.verify_release(self.app)


class OperationTests(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root=root=Path(tmp.name).resolve()
        for ctx in (patch.multiple(o,HOME=root,STATE=root/"operations",CONFIG=root/".config"),
                    patch.multiple(o.w,STATE=root/"packages",BREW=root/"bin/brew",CELLAR=root/"Cellar")):
            ctx.start()
            self.addCleanup(ctx.stop)
        for directory in (o.STATE,o.w.STATE,root/"docs",root/"bin"):
            directory.mkdir()
        (root/"bin/brew").touch()
        self.spec=root/"docs/maru-install-v1.json"
        self.spec.write_text(json.dumps(dict(version=1,profiles={"personal":["uv","starship"]})))
        (root/"Brewfile").write_text('brew "uv"\nbrew "starship"\n')
        tool=patch.object(o.w,"inspect",return_value=dict(status="설치 가능"))
        tool.start()
        self.addCleanup(tool.stop)
        self.token=o.plan(root,"personal")["token"]

    def test_missing_repository_notices(self):
        def missing(name):
            raise ValueError(name + " 저장소를 연결하세요.")
        with patch.object(o.w, "repo", side_effect=missing):
            errors = o.dashboard("personal")["errors"]
        self.assertCountEqual(errors, [name + " 저장소를 연결하세요." for name in o.REPOS])

    def test_batch_retry_ownership(self):
        path = o.STATE/"batch-id.json"
        current = o.plan(self.root,"personal")
        o.w.receipt("uv").write_text("a")
        current["rows"][0].update(install=False,remove=True)
        log = dict(profile="personal",action="install",requested=["uv","starship","git"],pending="starship",
                   completed=["uv"],installed={"uv":o.receipt_id("uv")},status="복구 확인 필요")
        o.save(path,log)
        view = o.batch_status(path,current)
        self.assertEqual(view["retry"],["starship"])
        self.assertTrue(view["undo"])
        o.w.receipt("uv").write_text("b")
        self.assertFalse(o.batch_status(path,current)["undo"])
        current["profile"]="public"
        self.assertFalse(o.batch_status(path,current)["retry"])
        link = o.STATE/"bad.json"
        link.symlink_to(path)
        with self.assertRaises(ValueError):
            o.batch_status(link,current)

    def test_optional_progress(self):
        def record(root,action,name):
            o.w.receipt(name).write_text("installed")
        with patch.object(o,"change",record),patch.dict(o.os.environ,MARU_BATCH_PROGRESS="1"),patch("builtins.print") as output:
            o.apply(self.root,"personal",self.token,"install",["uv","starship"])
            self.assertEqual([c.args[0] for c in output.call_args_list],["@maru:1","@maru:2"])

    def test_changed_manifest(self):
        (self.root/"Brewfile").write_text('brew "uv"')
        with patch.object(o,"change") as change, self.assertRaises(ValueError):
            o.apply(self.root,"personal",self.token,"install",["uv"])
        change.assert_not_called()

    def test_reject_arbitrary_tools(self):
        self.spec.write_text(json.dumps(dict(version=1,profiles={"personal":["../foo"]})))
        with self.assertRaises(ValueError):
            o.plan(self.root,"personal")

    def test_rollback_only_batch(self):
        actions=[]
        def record(root,action,name):
            actions.append((action,name))
            if name=="starship":
                raise ValueError("simulated failure")
            o.w.receipt(name).write_text("created")
        with patch.object(o,"change",record), self.assertRaisesRegex(ValueError,"되돌림 완료"):
            o.apply(self.root,"personal",self.token,"install",["uv","starship"])
        self.assertEqual(actions,[("install","uv"),("install","starship"),("remove","uv")])

    def test_no_removal_after_reinstall(self):
        receipt=o.w.receipt("uv")
        receipt.write_text("old")
        log=dict(installed={"uv":o.receipt_id("uv")})
        receipt.write_text("reinstalled")
        with patch.object(o,"change") as change:
            o.undo(self.root,log,o.STATE/"log.json")
            change.assert_not_called()
        self.assertEqual(log["status"],"복구 확인 필요")

    def test_preexisting_app(self):
        path=self.root/"Applications/Ghostty.app"
        path.mkdir(parents=True)
        with patch.object(o,"cask_path",return_value=path):
            self.assertEqual(o.cask_state("ghostty"),"외부 관리")
            with self.assertRaises(ValueError):
                o.change(self.root,"install","ghostty")

    def test_backup_restore(self):
        o.replace_text("starship.toml","before")
        ident=o.backup()
        o.replace_text("starship.toml","after")
        token=o.restore_plan(ident)[0]["token"]
        o.replace_text("starship.toml","third")
        with self.assertRaises(ValueError):
            o.restore(ident,token)
        self.assertEqual(o.snapshot()["starship.toml"],"third")
        o.restore(ident,o.restore_plan(ident)[0]["token"])
        self.assertEqual(o.snapshot()["starship.toml"],"before")
        self.assertEqual(len(list(o.STATE.glob("config-*.json"))),2)

    def test_untouched_links(self):
        o.CONFIG.mkdir()
        (o.CONFIG/"starship.toml").symlink_to(self.spec)
        with self.assertRaises(ValueError):
            o.backup()

    def test_fake_backup(self):
        o.replace_text("starship.toml","data")
        ident=o.backup()
        file=o.STATE/("config-"+ident+".json")
        value=json.loads(file.read_text())
        value["files"]["../../other"]="bad"
        value["checksum"]=o.digest(value["files"])
        file.write_text(json.dumps(value))
        with self.assertRaises(ValueError):
            o.restore_plan(ident)

    def test_git_fast_forward(self):
        root=self.root
        o.git(root,"init","-q","-b","main")
        o.git(root,"config","user.name","Test")
        o.git(root,"config","user.email","test@example.invalid")
        o.git(root,"remote","add","origin","https://github.com/leejongyoung/agent-workbench.git")
        o.git(root,"add",".")
        o.git(root,"commit","-qm","start")
        first=o.git(root,"rev-parse","HEAD")
        o.git(root,"commit","-qm","next","--allow-empty")
        second=o.git(root,"rev-parse","HEAD")
        o.git(root,"update-ref","refs/remotes/origin/main",second)
        o.git(root,"reset","--soft",first)
        with patch.object(o.w,"repo",return_value=root):
            original=o.repository
            self.assertTrue(original(o.REPOS[1])[1]["update"])
            (root/"user.txt").write_text("mine")
            self.assertFalse(original(o.REPOS[1])[1]["update"])
            (root/"user.txt").unlink()
            with patch.object(o,"repository",side_effect=lambda name,fetch:original(name)):
                with self.assertRaises(ValueError):
                    o.sync(o.REPOS[1],first,first)
                o.sync(o.REPOS[1],first,second)
            self.assertEqual(o.git(root,"rev-parse","HEAD"),second)
            o.git(root,"remote","set-url","origin","https://github.com/other/agent-workbench")
            with self.assertRaises(ValueError):
                original(o.REPOS[1])


if __name__=="__main__":
    unittest.main()
