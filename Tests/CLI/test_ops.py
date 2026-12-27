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
        signer = patch.object(o.signing, "_codesign")
        signer.start()
        self.addCleanup(signer.stop)
        for name in ("MaruLabRunner", "MaruKeyStore", "MaruDocPDF", "MaruNextTask", "MaruNodeProbe"):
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

    def release(self, build):
        info = dict(CFBundleIdentifier="local.maru.workbench", CFBundleExecutable="MaruWorkbench",
                    CFBundleVersion=str(build), CFBundleShortVersionString=f"1.0.{build}")
        encoded = o.plistlib.dumps(info)
        (self.app / "Contents/Info.plist").write_bytes(encoded)
        binary = self.app / "Contents/MacOS/MaruWorkbench"
        binary.parent.mkdir(exist_ok=True)
        binary.write_text(str(build))
        return encoded.decode()

    def test_deploy_preserves_install_when_staged_or_final_identity_changes(self):
        manifest = self.release(1)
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
                    patch.object(o, "git", return_value=manifest), patch.object(o.w, "run", run), \
                    patch.object(o.signing, "require_personal_key"), patch.object(o.signing, "_identity", identity), \
                    patch.object(o.shutil, "disk_usage") as disk:
                disk.return_value.free=2<<30
                preview = o.execute(["deploy-plan","abc"])
                self.assertFalse(preview["blocked"])
                with self.assertRaisesRegex(ValueError, "앱 식별 조건"):
                    o.deploy("abc",preview["token"])
                self.assertEqual(self.app.stat().st_ino, original)
                self.assertEqual(o.execute(["versions"]), [])

    def test_deploy_rejects_changed_install_or_low_capacity_before_build(self):
        manifest = self.release(2)
        with patch.multiple(o, APP=self.app, ROOT=self.home), \
                patch.object(o, "repository", return_value=(self.home, dict(head="abc", build=True))), \
                patch.object(o, "git", return_value=manifest), patch.object(o.w,"run") as run, \
                patch.object(o.signing, "require_personal_key"), \
                patch.object(o.signing, "_identity",return_value=(o.signing._LEAF,o.signing._REQUIREMENT)), \
                patch.object(o.shutil, "disk_usage") as disk:
            disk.return_value.free=0
            blocked = o.execute(["deploy-plan","abc"])
            self.assertTrue(blocked["blocked"])
            self.assertIn("여유 공간 부족",blocked["changes"][-1])
            disk.return_value.free=2<<30
            approved = o.execute(["deploy-plan","abc"])
            self.assertFalse(approved["blocked"])
            self.release(1)
            with self.assertRaisesRegex(ValueError,"계획이 변경"):
                o.execute(["deploy","abc",approved["token"]])
            run.assert_not_called()

    def test_preflight_blocks_corrupt_source(self):
        manifest=self.release(2)
        with patch.multiple(o, APP=self.app, ROOT=self.home), \
                patch.object(o, "repository", return_value=(self.home,dict(head="abc",build=True))), \
                patch.object(o, "git",side_effect=[manifest,ValueError("corrupt object")]):
            preview=o.execute(["deploy-plan","abc"])
            self.assertTrue(preview["blocked"])
            self.assertFalse(preview["token"])
            self.assertIn("무결성 확인 실패",preview["changes"][-1])

    def test_rollback_rejects_untrusted_backup_and_only_swaps_app(self):
        ident = "20260903-231100"
        old = self.home/"backups"/ident/"previous.bundle"
        self.release(1)
        o.shutil.copytree(self.app,old)
        self.release(2)
        data = self.home/"settings"
        data.write_text("unchanged")
        pinned = (o.signing._LEAF,o.signing._REQUIREMENT)
        with patch.multiple(o, APP=self.app, ROOT=self.home), patch.object(o.signing,"_identity") as identity:
            identity.side_effect=lambda path: (None,"") if path==old else pinned
            with self.assertRaises(ValueError):
                o.rollback_plan(ident)
            identity.side_effect=None
            identity.return_value=pinned
            token=o.rollback_plan(ident)["token"]
            o.rollback(ident,token)
            self.assertEqual(o.inspect_app(self.app)["build"],1)
            self.assertEqual(o.inspect_app(old.parent/"restored-from.bundle")["build"],2)
            self.assertEqual(data.read_text(),"unchanged")
            self.assertEqual(o.execute(["versions"]),[])

    def test_older_install_may_lack_new_helper_but_update_must_include_it(self):
        (self.helpers / "MaruNodeProbe").unlink()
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
            raise o.w.MissingRepository(name + " 저장소를 연결하세요.")
        resources = self.root/"Contents/Resources"
        resources.mkdir(parents=True)
        (resources/self.spec.name).write_bytes(self.spec.read_bytes())
        notices = [name + " 저장소를 연결하세요." for name in o.REPOS]
        bundled = "구성 저장소 미연결 · 앱에 포함된 설치 목록을 사용하며 실행 전 개인 서명을 확인합니다."
        for base, expected in ((self.root,notices),(resources,notices+[bundled])):
            with self.subTest(base=base), patch.object(o.w,"BASE",base), patch.object(o.w,"repo",side_effect=missing):
                result = o.dashboard("personal")
                self.assertCountEqual(result["errors"],expected)
                self.assertEqual(result["unlinked"],list(o.REPOS))
                self.assertFalse(result["fetchRequested"])

    def test_failed_fetch_does_not_mean_unconfigured(self):
        with patch.object(o, "repository", side_effect=ValueError("Git 작업 실패")):
            result = o.dashboard("personal",fetch=True)
        self.assertTrue(result["fetchRequested"])
        self.assertFalse(result["unlinked"])
        self.assertFalse(result["repos"])

    def test_only_unconfigured_mac_can_use_signed_install_list(self):
        resources = self.root/"Contents/Resources"
        resources.mkdir(parents=True)
        (resources/"maru-install-v1.json").write_bytes(self.spec.read_bytes())
        with patch.object(o.w,"BASE",resources),patch.object(o.w,"repo",side_effect=o.w.MissingRepository()), \
                patch.object(o.signing,"verify_release",side_effect=ValueError("서명 불일치")):
            profile = o.profile_root("personal")
            self.assertTrue(o.declared(profile,"uv"))
            self.assertFalse(o.declared(profile,"ghostty"))
            token = o.plan(profile,"personal")["token"]
            self.assertNotEqual(token,self.token)
            with self.assertRaisesRegex(ValueError,"서명 불일치"):
                o.execute(["apply","personal",token,"install","uv"])
            with patch.object(o.w,"repo",side_effect=ValueError("origin 불일치")):
                with self.assertRaisesRegex(ValueError,"origin 불일치"):
                    o.profile_root("personal")
            with patch.object(o.w,"repo",return_value=self.root):
                with self.assertRaisesRegex(ValueError,"계획이 변경"):
                    o.execute(["apply","personal",token,"install","uv"])

    def test_versioned_checkpoint_and_legacy_read(self):
        o.w.receipt("uv").write_text("receipt")
        def inspect(root,name):
            return dict(status="MARU 관리",version="1.2.3") if name=="uv" else dict(status="설치 기록 확인 필요",version="stale")
        with patch.object(o.w,"inspect",inspect):
            before=o.plan(self.root,"personal")
            self.assertEqual([row["presence"] for row in before["rows"]],["installed","unknown"])
            self.assertIsNone(before["rows"][1]["version"])
            o.checkpoint(self.root,"personal",before["token"])
        record=next(o.STATE.glob("selection-*.json"))
        current=o.plan(self.root,"personal")
        snapshot=o.recovery(current,record)
        self.assertEqual(snapshot["versions"],{"uv":"1.2.3"})
        self.assertEqual(snapshot["missing"],["uv"])
        self.assertEqual(current["rows"][0]["presence"],"missing")
        legacy=json.loads(record.read_text())["data"]
        del legacy["versions"]
        o.save(record,dict(data=legacy,checksum=o.digest(legacy)))
        restored=o.recovery(current,record)
        self.assertEqual(restored["packages"],["uv"])
        self.assertEqual(restored["versions"],{})

    def test_cask_version_from_plist_and_corrupt_receipt_isolated(self):
        path=self.root/"Applications/Ghostty.app"
        (path/"Contents").mkdir(parents=True)
        info=path/"Contents/Info.plist"
        info.write_bytes(o.plistlib.dumps(dict(CFBundleIdentifier="com.example.ghostty",CFBundleShortVersionString="1.1")))
        o.save(o.cask_record("ghostty"),dict(file=o.w.fingerprint(info)))
        (self.root/"Brewfile.desktop").write_text('cask "ghostty"')
        self.spec.write_text(json.dumps(dict(version=1,profiles={"personal":["ghostty","uv"]})))
        with patch.object(o,"cask_path",return_value=path):
            row=o.plan(self.root,"personal")["rows"][0]
            self.assertEqual((row["version"],row["presence"]),("1.1","installed"))
            o.cask_record("ghostty").write_text("bad json")
            app,tool=o.plan(self.root,"personal")["rows"]
            self.assertEqual(app["presence"],"unknown")
            self.assertFalse(app["install"] or app["remove"])
            self.assertTrue(tool["install"])

    def test_deeply_nested_policy_blocks_only_the_install_plan(self):
        standards = self.spec.with_name("maru-standards-v1.json")
        for file in (self.spec,standards):
            with self.subTest(file=file.name), patch.object(o,'profile_root',return_value=self.root), patch.object(o,'REPOS',()):
                self.spec.write_text(json.dumps(dict(version=1,profiles={'public':['uv']})))
                file.write_text('['*1200+']'*1200)
                result = o.dispatch(['plan','public'])
                self.assertEqual(result['rows'],[])
                self.assertEqual(result['token'],'')
                self.assertEqual(result['errors'],['프로필 규격 확인 필요 · '+file.name])

    def test_install_and_standards_versions_must_be_json_integers(self):
        standards = self.spec.with_name("maru-standards-v1.json")
        standards.write_text(json.dumps(dict(version=1,profiles={"personal":{"required":["uv"]}})))
        with patch.object(o,"profile_root",return_value=self.root), patch.object(o,"REPOS",()):
            for file in (self.spec,standards):
                spec = json.loads(file.read_text())
                for version in (True,1.0):
                    with self.subTest(file=file.name,version=version):
                        file.write_text(json.dumps(dict(spec,version=version)))
                        result = o.dispatch(["plan","personal"])
                        self.assertEqual((result["rows"],result["token"]),([],""))
                        self.assertEqual(result["errors"],["프로필 규격 확인 필요 · "+file.name])
                file.write_text(json.dumps(spec))
            result = o.dispatch(["plan","personal"])
        self.assertTrue(result["token"])
        self.assertEqual([row["id"] for row in result["rows"] if row["suggested"]],["uv"])

    def test_missing_or_malformed_required_packages_identify_the_standards_file(self):
        standards = self.spec.with_name("maru-standards-v1.json")
        for profiles in ({}, {"personal":{}}, {"personal":{"required":"uv"}},
                         {"personal":{"required":["uv","uv"]}}, {"personal":{"required":[{}]}}):
            with self.subTest(profiles=profiles), patch.object(o,"profile_root",return_value=self.root), \
                    patch.object(o,"REPOS",()):
                standards.write_text(json.dumps(dict(version=1,profiles=profiles)))
                result = o.dispatch(["plan","personal"])
                self.assertEqual((result["rows"],result["token"]),([],""))
                self.assertEqual(result["errors"],["프로필 규격 확인 필요 · "+standards.name])

    def test_deeply_nested_records_do_not_hide_the_plan_or_valid_history(self):
        ident = '20261220-100000-000001'
        broken = [f'selection-public-20261220-100000-{i:06d}.json' for i in range(1,6)]
        broken.append('batch-'+ident+'.json')
        for name in broken:
            (o.STATE/name).write_text('['*1200+']'*1200)
        older = '20261219-100000-000001'
        data = dict(version=1,profile='public',packages=['uv'])
        o.save(o.STATE/f'selection-public-{older}.json',dict(data=data,checksum=o.digest(data)))
        o.save(o.STATE/f'batch-{older}.json',dict(profile='public',status='완료',action='install',
                                                 installed={},completed=['uv'],pending=''))
        self.spec.write_text(json.dumps(dict(version=1,profiles={'public':['uv','starship']})))
        with patch.object(o,'profile_root',return_value=self.root), patch.object(o,'REPOS',()):
            result = o.dispatch(['plan','public'])
        self.assertEqual([row['id'] for row in result['rows']],['uv','starship'])
        for key in ('selections','batches'):
            self.assertEqual([row['id'] for row in result[key]],[older])
        self.assertCountEqual([error.split(' · ')[-1] for error in result['errors']],broken)
        with self.assertRaisesRegex(ValueError,'작업 기록'):
            o.execute(['undo',ident,'old-token'])

    def test_inconsistent_batches_are_excluded_from_history(self):
        invalid = [
            (['git'], [], 'not-a-package', '완료'),
            (['git'], [], '', '완료'),
            (['git'], ['git'], 'git', '완료'),
            (['git','uv'], ['uv'], 'git', '진행 중'),
            (['git','uv'], [], 'uv', '실패'),
            (['git','git'], ['git','git'], '', '완료'),
        ]
        files = []
        for i,(requested,completed,pending,status) in enumerate(invalid):
            name = f'batch-20261220-100000-{i:06d}.json'
            files.append(name)
            o.save(o.STATE/name,dict(profile='personal',action='install',installed={},requested=requested,
                                    completed=completed,pending=pending,status=status))
        with patch.object(o,'profile_root',return_value=self.root), patch.object(o,'REPOS',()):
            result = o.dispatch(['plan','personal'])
        self.assertEqual(result['batches'],[])
        self.assertCountEqual(result['errors'],['작업 기록 확인 필요 · '+name for name in files])

    def test_unknown_batch_status_blocks_undo_without_hiding_older_recovery(self):
        ident = "20261220-100000-000003"
        path = o.STATE/f"batch-{ident}.json"
        o.w.receipt("uv").write_text("installed")
        log = dict(profile="personal",action="install",status="BROKEN",completed=["git","uv"],
                   pending="",installed={"uv":o.receipt_id("uv")})
        o.save(path,log)
        o.save(o.STATE/"batch-20261220-100000-000002.json",dict(log,status="복구 확인 필요 · 필수 도구 유지"))
        o.save(o.STATE/"batch-20261220-100000-000001.json",dict(log,status="되돌림 완료 · 필수 도구 유지",installed={}))
        with patch.object(o,"profile_root",return_value=self.root), patch.object(o,"REPOS",()), \
                patch.object(o.w,"inspect",return_value=dict(status="MARU 관리")), patch.object(o,"change") as change:
            self.spec.write_text(json.dumps(dict(version=1,profiles={"personal":["uv"]})))
            result = o.dispatch(["plan","personal"])
            self.assertTrue(result["token"])
            self.assertEqual(result["errors"],["작업 기록 확인 필요 · "+path.name])
            self.assertEqual([(b["status"],b["undo"]) for b in result["batches"]],
                             [("복구 확인 필요 · 필수 도구 유지",True),("되돌림 완료 · 필수 도구 유지",False)])
            token = o.digest([path.name,result["token"],log])
            with self.assertRaisesRegex(ValueError,"작업 기록 확인 필요"):
                o.execute(["undo",ident,token])
            change.assert_not_called()
        self.assertEqual(json.loads(path.read_text()),log)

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

    def test_partial_failure_preserves_success_and_never_retries_it(self):
        actions=[]
        def record(root,action,name):
            actions.append((action,name))
            if name=="starship":
                raise ValueError("simulated failure")
            o.w.receipt(name).write_text("created")
        with patch.object(o,"change",record), self.assertRaisesRegex(ValueError,"일부 성공"):
            o.apply(self.root,"personal",self.token,"install",["uv","starship"])
        self.assertEqual(actions,[("install","uv"),("install","starship")])
        log=next(o.STATE.glob("batch-*.json"))
        view=o.batch_status(log,o.plan(self.root,"personal"))
        self.assertEqual(view["completed"],["uv"])
        self.assertEqual(view["retry"],["starship"])
        self.assertEqual(view["status"],"일부 성공")
        self.assertIsNotNone(view["finished"])
        self.assertTrue(o.w.receipt("uv").is_file())

    def test_interrupted_batch_rechecks_pending_and_rejects_changed_undo(self):
        path=o.STATE/"batch-20260903-231100-123456.json"
        o.w.receipt("uv").write_text("a")
        def inspect(root,name):
            return dict(status="MARU 관리",version="1") if name=="uv" else dict(status="설치 가능")
        log=dict(profile="personal",action="install",requested=["uv","starship"],pending="starship",
                 completed=["uv"],installed={"uv":o.receipt_id("uv")},status="진행 중")
        o.save(path,log)
        with patch.object(o.w,"inspect",inspect),patch.object(o.w,"repo",return_value=self.root), \
                patch.object(o,"change") as change:
            view=o.batch_status(path,o.plan(self.root,"personal"))
            self.assertEqual(view["status"],"중단")
            self.assertEqual(view["retry"],["starship"])
            self.assertTrue(view["undoToken"])
            log["status"]="일부 성공"
            o.save(path,log)
            with self.assertRaisesRegex(ValueError,"기록이 변경"):
                o.execute(["undo",view["id"],view["undoToken"]])
            change.assert_not_called()

    def test_revalidates_remaining_package_immediately_before_install(self):
        actions=[]
        def first(root,action,name):
            actions.append(name)
            o.w.receipt(name).write_text("ok")
            (root/"Brewfile").write_text('brew "uv"')
        with patch.object(o,"change",first),self.assertRaisesRegex(ValueError,"승인 후"):
            o.apply(self.root,"personal",self.token,"install",["uv","starship"])
        self.assertEqual(actions,["uv"])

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

    def test_backup_approval_checks_content_without_disclosing_it(self):
        o.replace_text("starship.toml","private-value")
        preview=o.dispatch(["backup-plan"])
        self.assertNotIn("private-value",json.dumps(preview))
        o.replace_text("starship.toml","changed")
        with self.assertRaisesRegex(ValueError,"변경"):
            o.execute(["backup",preview["token"]])
        self.assertFalse(list(o.STATE.glob("config-*.json")))

    def test_backup_restore(self):
        o.replace_text("starship.toml","before")
        ident=o.backup()
        o.replace_text("starship.toml","after")
        preview=o.restore_plan(ident)[0]
        self.assertEqual(preview["previous"],{"starship.toml":"기존 설정"})
        token=preview["token"]
        o.replace_text("starship.toml","third")
        with self.assertRaises(ValueError):
            o.restore(ident,token)
        self.assertEqual(o.snapshot()["starship.toml"],"third")
        o.restore(ident,o.restore_plan(ident)[0]["token"])
        self.assertEqual(o.snapshot()["starship.toml"],"before")
        self.assertEqual(len(list(o.STATE.glob("config-*.json"))),2)

    def restore_with_undo(self,ident):
        old=set(o.STATE.glob("config-*.json"))
        o.restore(ident,o.restore_plan(ident)[0]["token"])
        saved,=set(o.STATE.glob("config-*.json"))-old
        return saved.stem[7:]

    def test_undo_from_empty_config_and_preserve_later_edits(self):
        theme,shell="ghostty/themes/Maru","starship.toml"
        o.replace_text(theme,"color\r\n")
        o.replace_text(shell,"initial")
        source=o.backup()
        for name in (theme,shell):
            (o.CONFIG/name).unlink()
        undo=self.restore_with_undo(source)
        preview=o.dispatch(["preview",undo])
        self.assertCountEqual(preview["remove"],[theme,shell])
        o.replace_text(shell,"user edit")
        with self.assertRaises(ValueError):
            o.restore(undo,preview["token"])
        self.assertEqual(o.snapshot(),{theme:"color\r\n",shell:"user edit"})
        preview=o.dispatch(["preview",undo])
        self.assertEqual((preview["remove"],preview["keep"]),([theme],[shell]))
        redo=self.restore_with_undo(undo)
        self.assertEqual(o.snapshot(),{shell:"user edit"})
        self.restore_with_undo(redo)
        self.assertEqual(o.snapshot(),{theme:"color\r\n",shell:"user edit"})

    def test_restore_never_infers_deletion_from_absent_or_changed_metadata(self):
        theme,shell="ghostty/themes/Maru","starship.toml"
        o.replace_text(theme,"theme")
        source=o.backup()
        (o.CONFIG/theme).unlink()
        o.replace_text(shell,"existing")
        self.assertEqual(o.restore_plan(source)[0]["remove"],[])
        undo=self.restore_with_undo(source)
        file=o.STATE/("config-"+undo+".json")
        data=json.loads(file.read_text())
        data["created"][shell]=o.digest("existing")
        data["checksum"]=o.digest([data["files"],data["created"]])
        file.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError,"무결성"):
            o.restore_plan(undo)
        self.assertEqual(o.snapshot(),{theme:"theme",shell:"existing"})

    def test_failed_removal_rolls_back_file_deletion_and_content(self):
        theme,shell,other="ghostty/themes/Maru","starship.toml","herdr/config.toml"
        for n in (theme,shell,other):
            o.replace_text(n,"restored")
        source=o.backup()
        for n in (theme,shell):
            (o.CONFIG/n).unlink()
        o.replace_text(other,"different")
        undo=self.restore_with_undo(source)
        preview=o.restore_plan(undo)[0]
        original=Path.unlink
        def denied(path):
            if path==o.CONFIG/shell:
                raise PermissionError("denied")
            original(path)
        with patch.object(Path,"unlink",denied),self.assertRaises(PermissionError):
            o.restore(undo,preview["token"])
        self.assertEqual(o.snapshot(),{theme:"restored",shell:"restored",other:"restored"})

    def test_escaped_config_backup_is_restorable_in_both_directions(self):
        text="\x1b"*430000
        for name in o.FILES:
            o.replace_text(name,text)
        source=o.backup(o.dispatch(["backup-plan"])["token"])
        o.replace_text("starship.toml","changed")
        undo=self.restore_with_undo(source)
        self.assertEqual(o.snapshot(),dict.fromkeys(o.FILES,text))
        o.restore(undo,o.restore_plan(undo)[0]["token"])
        self.assertEqual(o.snapshot()["starship.toml"],"changed")

    def test_utf8_config_limit_is_in_bytes(self):
        o.replace_text("starship.toml","한"*349526)
        for action in ("backup-plan","backup"):
            with self.assertRaisesRegex(ValueError,"설정 파일"):
                o.dispatch([action])
        self.assertFalse(list(o.STATE.glob("config-*.json")))

    def test_backup_and_restore_preserve_line_endings_and_require_reapproval(self):
        name="starship.toml"
        original="# 테스트\r\n# 설정\r\n"
        lf=original.replace("\r\n","\n")
        o.replace_text(name,original)
        plan=o.dispatch(["backup-plan"])
        ident=o.backup(plan["token"])
        o.replace_text(name,lf)
        with self.assertRaisesRegex(ValueError,"변경"):
            o.backup(plan["token"])
        preview=o.restore_plan(ident)[0]
        self.assertEqual(preview["changes"],[name])
        o.replace_text(name,lf.replace("\n","\r"))
        with self.assertRaisesRegex(ValueError,"다시 확인"):
            o.restore(ident,preview["token"])
        o.restore(ident,o.restore_plan(ident)[0]["token"])
        self.assertEqual((o.CONFIG/name).read_bytes(),original.encode())

    def test_invalid_utf8_stops_backup_without_exposing_content(self):
        o.CONFIG.mkdir()
        (o.CONFIG/"starship.toml").write_bytes(b"private\xff")
        for args in (["backup-plan"],["backup"]):
            with self.assertRaisesRegex(ValueError,"설정.*UTF-8") as failure:
                o.dispatch(args)
            self.assertNotIn("private",str(failure.exception))
            self.assertNotIn("codec",str(failure.exception))
        self.assertFalse(list(o.STATE.glob("config-*.json")))

    def test_untouched_links(self):
        o.CONFIG.mkdir()
        (o.CONFIG/"starship.toml").symlink_to(self.spec)
        with self.assertRaises(ValueError):
            o.backup()

    def test_damaged_backup_blocks_preview_and_restore(self):
        o.replace_text("starship.toml","before")
        ident=o.backup()
        o.replace_text("starship.toml","after")
        token=o.dispatch(["preview",ident])["token"]
        file=o.STATE/("config-"+ident+".json")
        for text in ('{"files":{"starship.toml":"private-value', '[]', '{}', '{"files":{}}'):
            file.write_text(text)
            for args in (["preview",ident],["restore",ident,token]):
                with self.subTest(text=text,args=args),self.assertRaisesRegex(ValueError,"다른 백업") as raised:
                    o.dispatch(args)
                self.assertNotIn("private-value",str(raised.exception))
                self.assertEqual(o.snapshot()["starship.toml"],"after")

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
