"""Exercise the same status/plan/apply actions as Swift with an isolated brew prefix."""
from datetime import datetime,timedelta,timezone
import json
import os
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import studio as s
import workbench as w
import ops
import antivirus


class InstallTargets(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()/"임시 경로"
        self.prefix = self.root/"brew"
        self.bin = self.prefix/"bin"
        self.bin.mkdir(parents=True)
        (self.bin/"brew").touch()
        self.apps = self.root/"Applications"
        self.state = self.root/"state"
        self.state.mkdir()
        for ctx in [patch.multiple(w,HOME=self.root,STATE=self.state,BREW=self.bin/"brew",CELLAR=self.prefix/"Cellar"),
                    patch.multiple(s,ROOT=self.root/"studio",APPLICATIONS=self.apps,OPT=self.prefix/"opt"),
                    patch.object(s,"policy",return_value={key:list(group) for key,group in s.PACKAGES.items()}),
                    patch.object(s,"listen",return_value="미감지"),patch.object(s,"service_states",return_value={}),
                    patch.object(s,"process_id",return_value=""),patch.object(s.network,"read_profile",return_value=("public",{"github":False})),
                    patch.object(s.ax_security,"ROOT",self.root/"security"),
                    patch.object(s,"brew",side_effect=self.brew),patch.dict(os.environ,PATH=str(self.bin))]:
            ctx.start()
            self.addCleanup(ctx.stop)

    def brew(self,op,kind,*args):
        self.assertEqual(op,"install")
        name = args[-1]
        if kind=="--cask":
            self.assertEqual(args[0],"--appdir="+str(self.apps))
            title = s.APP_NAMES.get(name) or ops.CASKS[name]
            app = self.apps/(title+".app")/"Contents"
            app.mkdir(parents=True)
            (app/"Info.plist").touch()
            return
        self.assertEqual(kind,"--formula")
        dest = w.CELLAR/name/"1.0"
        (dest/"bin").mkdir(parents=True)
        (dest/"INSTALL_RECEIPT.json").write_text("{}")
        s.OPT.mkdir(exist_ok=True)
        (s.OPT/name).symlink_to(dest)
        for tool in (["clamscan","freshclam"] if name=="clamav" else [name]):
            exe = dest/"bin"/tool
            exe.touch(mode=0o755)
            (self.bin/tool).symlink_to(exe)

    def database(self,cache=None,stale=False):
        folder = (cache or s.ax_security.cache_dir())/"db"
        folder.mkdir(parents=True,exist_ok=True)
        now = datetime.now(timezone.utc)
        (folder/"trivy.db").write_bytes(b"previous" if stale else b"downloaded")
        (folder/"metadata.json").write_text(json.dumps(dict(
            Version=2,UpdatedAt=(now-timedelta(days=2)).strftime("%Y-%m-%dT%H:%M:%S.123456789Z"),
            NextUpdate=(now+timedelta(days=-1 if stale else 1)).isoformat())))
        return folder

    def trivy_row(self,*args):
        return next(row for row in s.main(["security","status",*args])["rows"]
                    if row.get("kind")=="tool" and row["title"]==s.ax_security.TOOLS["trivy"])

    def test_visible_install_actions(self):
        for page in ("security","java","database","containers"):
            for name in s.PACKAGES[page]:
                with self.subTest(page=page,name=name):
                    action = "install-"+name
                    rows = s.main([page,"status"])["rows"]
                    self.assertIn(action,[b["id"] for row in rows for b in row["buttons"]])
                    plan = s.main([page,"plan",action])
                    self.assertIn(str(self.root),plan["message"])
                    with self.assertRaises(ValueError):
                        s.main([page,"apply",action,"bad"])
                    s.main([page,"apply",action,plan["token"]])
                    rows = s.main([page,"status"])["rows"]
                    actions = [b["id"] for row in rows for b in row["buttons"]]
                    self.assertNotIn(action,actions)
                    if name in s.APP_NAMES:
                        self.assertIn("open-"+name,actions)
                    else:
                        self.assertTrue(s.owns(name))
                        if page == "security":
                            self.assertTrue(s.scanner_ready(name))
                            if name=="trivy":
                                self.database()
                            panel = s.Page(page,self.root)
                            s.ax_security.panel(panel)
                            self.assertIn("scan-"+name,panel.actions)

    def test_supply_scan_requires_target_and_valid_binary(self):
        self.brew("install","--formula","trivy")
        def actions(*args):
            rows = s.main(["security","status",*args])["rows"]
            return {b["id"] for row in rows for b in row["buttons"]}
        project = self.root/"project"
        project.mkdir()
        target = ["--folder",str(project)]
        with self.assertRaises(ValueError):
            actions("--folder",str(self.root))
        self.assertNotIn("scan-trivy",actions(*target))
        self.assertIn("DB 없음",self.trivy_row()["status"])
        self.database()
        self.assertNotIn("scan-trivy",actions())
        self.assertIn("scan-trivy",actions(*target))
        plan = s.main(["security","plan","scan-trivy",*target])
        self.assertIn("로컬 DB",plan["message"])
        (self.bin/"trivy").unlink()
        self.assertNotIn("scan-trivy",actions(*target))

    def test_db_status_and_approval_are_local_and_bound_to_policy_and_files(self):
        self.brew("install","--formula","trivy")
        db = self.database(stale=True)
        action = "update-trivy-db"
        def actions():
            return {button["id"] for button in self.trivy_row()["buttons"]}
        with patch.object(subprocess,"run") as run:
            self.assertNotIn(action,actions())
            self.assertTrue(self.trivy_row()["warning"])
            self.assertIn("갱신 필요",self.trivy_row()["status"])
            for profile,valid,github in (("si",True,True),("personal",False,True),("personal",True,False)):
                s.network.read_profile.return_value = profile,dict(valid=valid,github=github)
                with self.assertRaises(ValueError):
                    s.main(["security","plan",action])
            s.network.read_profile.return_value = "personal",dict(valid=True,github=True)
            plan = s.main(["security","plan",action])
            self.assertIn("ghcr.io",plan["message"])
            self.assertIn("프로젝트를 검사하거나 전송하지 않습니다",plan["message"])
            with self.assertRaises(ValueError):
                s.main(["security","apply",action,"invalid"])
            fleet = self.root/".config/maru/fleet.json"
            fleet.parent.mkdir(parents=True)
            fleet.write_text(json.dumps(dict(offline=True,devices=[dict(id="local",role="home")])))
            with self.assertRaises(ValueError):
                s.main(["security","apply",action,plan["token"]])
            fleet.unlink()
            (db/"trivy.db").write_bytes(b"other")
            with self.assertRaises(ValueError):
                s.main(["security","apply",action,plan["token"]])
            (db/"metadata.json").write_text('{"private":"neverprint"}')
            row = self.trivy_row()
            self.assertIn("미확인",row["status"])
            self.assertNotIn("neverprint",str(row))
            self.assertIn(action,actions())
            (db/"trivy.db").unlink()
            (db/"trivy.db").symlink_to(db/"metadata.json")
            self.assertNotIn(action,actions())
            run.assert_not_called()

    def test_db_only_exchange_and_rollback(self):
        self.brew("install","--formula","trivy")
        s.network.read_profile.return_value = "personal",dict(valid=True,github=True)
        db = self.database(stale=True)
        old = (db/"metadata.json").read_bytes()
        action = "update-trivy-db"
        plan = s.main(["security","plan",action])
        apply = ["security","apply",action,plan["token"]]
        def download(args,**kwargs):
            self.assertIn("--download-db-only",args)
            self.assertNotIn("--offline-scan",args)
            self.assertNotIn("--skip-db-update",args)
            temp = args[args.index("--cache-dir")+1]
            self.assertNotEqual(temp,db.parent)
            self.assertEqual(kwargs["env"]["HOME"],str(temp))
            self.assertEqual(kwargs["cwd"],temp)
            self.database(temp)
            return subprocess.CompletedProcess(args,0)
        def corrupt(source,target,replace):
            original(source,target,replace)
            if target==db:
                (db/"metadata.json").write_text("{}")
        original = s.ax_security.exchange
        for failure in (subprocess.TimeoutExpired("neverprint",360),subprocess.CompletedProcess([],1,stderr=b"neverprint")):
            with patch.object(subprocess,"run",side_effect=[failure]),self.assertRaises(ValueError) as error:
                s.main(apply)
            self.assertNotIn("neverprint",str(error.exception))
            self.assertEqual((db/"metadata.json").read_bytes(),old)
        with patch.object(subprocess,"run",side_effect=download):
            with patch.object(s.ax_security,"exchange",side_effect=corrupt),self.assertRaisesRegex(ValueError,"복구했습니다"):
                s.main(apply)
            self.assertEqual((db/"metadata.json").read_bytes(),old)
            result = s.main(apply)
        self.assertIn("재확인 완료",result["message"])
        self.assertEqual((db/"trivy.db").read_bytes(),b"downloaded")
        self.assertFalse(self.trivy_row()["warning"])
        self.assertNotIn(action,str(self.trivy_row()))
        self.assertEqual(list(db.parent.iterdir()),[db])

    def test_stale_scan_is_offline_and_summarizes_warnings_without_raw_text(self):
        self.brew("install","--formula","trivy")
        self.database(stale=True)
        project = self.root/"project"
        project.mkdir()
        target = ["--folder",str(project)]
        plan = s.main(["security","plan","scan-trivy",*target])
        self.assertIn("기한이 지난",plan["message"])
        def scan(args,**kwargs):
            for flag in ("--offline-scan","--skip-db-update","--skip-java-db-update","--disable-telemetry"):
                self.assertIn(flag,args)
            self.assertNotIn("--download-db-only",args)
            args[args.index("--output")+1].write_text(json.dumps(
                dict(SchemaVersion=2,Results=[dict(Vulnerabilities=[{"Title":"neverprint"}])])))
            return subprocess.CompletedProcess(args,0,stderr=(
                b"WARN failed to parse lockfile neverprint\nWARN [pom] neverprint\n"
                b"WARN [python] site-packages directory not found. Skipping license detection. path=neverprint"))
        with patch.object(subprocess,"run",side_effect=scan):
            result = s.main(["security","apply","scan-trivy",plan["token"],*target])
        entry = next(s.ax_security.ROOT.glob("*.summary")).read_text()
        self.assertNotIn("neverprint",entry+str(result))
        self.assertEqual(json.loads(entry)["reasons"],["db_due","dependencies","java","python_license"])
        self.database()
        rows = s.main(["security","status"])["rows"]
        row = next(item for item in rows if item.get("kind")=="history")
        self.assertTrue(row["warning"] and row["findings"])
        self.assertIn("탐지 1건",row["detail"])
        self.assertIn("Python 라이선스 검사 생략",row["detail"])
        self.assertNotIn("원인 미확인",row["detail"])
        self.assertIn("조치 여부 미확인",row["detail"])
        self.assertFalse(self.trivy_row()["warning"])

    def test_gitleaks_follow_up_is_not_a_retroactive_resolution(self):
        self.brew("install","--formula","gitleaks")
        project = self.root/"project"
        project.mkdir()
        target = ["--folder",str(project)]
        def scan(args,**kwargs):
            args[args.index("--report-path")+1].write_text(json.dumps([{"Secret":"neverprint"}]*24))
            return subprocess.CompletedProcess(args,1,stderr=b"1:30PM WRN leaks found: 24")
        with patch.object(subprocess,"run",side_effect=scan):
            plan = s.main(["security","plan","scan-gitleaks",*target])
            result = s.main(["security","apply","scan-gitleaks",plan["token"],*target])
        self.assertIn("폐기",result["message"])
        self.assertNotIn("neverprint",str(result))
        root = s.ax_security.ROOT
        first = json.loads(next(root.glob("*.summary")).read_text())
        self.assertNotIn("neverprint",str(first))
        latest = dict(first,count=0)
        (root/"z.summary").write_text(json.dumps(dict(latest,project="000000000000")))
        def history():
            rows = s.main(["security","status"])["rows"]
            return next(row for row in rows if row.get("findings"))
        self.assertNotIn("이후 같은 경로",history()["detail"])
        (root/"z.summary").write_text(json.dumps(latest))
        prior = history()
        self.assertFalse(prior["warning"])
        self.assertIn("탐지 24건",prior["detail"])
        self.assertIn("이후 같은 경로",prior["detail"])
        self.assertIn("탐지 0건",prior["detail"])
        self.assertIn("해결 여부는 별도 확인",prior["detail"])

    def test_history_keeps_five_readable_scans_after_invalid_records(self):
        root = s.ax_security.ROOT
        root.mkdir()
        for i in range(6):
            (root/f"{i}.summary").write_text(json.dumps(dict(tool="syft",count=i,date="2024-02-29")))
        (root/"z.summary").write_text("["*1500+"]"*1500)
        (root/"y.summary").write_text(json.dumps(dict(tool="syft",count=99,date="2024-02-30")))
        rows = s.main(["security","status"])["rows"]
        history = [row for row in rows if row.get("kind")=="history"]
        self.assertEqual([row["detail"].split("구성요소 ")[1] for row in history if not row["warning"]],
                         [f"{i}개" for i in range(5,0,-1)])
        self.assertIn("2건을 제외",next(row["detail"] for row in history if row["warning"]))

    def test_supply_history_distinguishes_inventory_and_partial_scan(self):
        root = s.ax_security.ROOT
        root.mkdir()
        for tool,count,warning in [("syft",17,False),("trivy",0,True)]:
            (root/(tool+".summary")).write_text(json.dumps(dict(
                tool=tool,count=count,warning=warning,date="2026-04-03",project="abc123")))
        rows = s.main(["security","status"])["rows"]
        history = {row["title"]:row["detail"] for row in rows if row.get("kind")=="history"}
        inventory = history[s.ax_security.TOOLS["syft"]]
        self.assertIn("구성요소 17개",inventory)
        self.assertNotIn("탐지",inventory)
        partial = history[s.ax_security.TOOLS["trivy"]]
        self.assertIn("탐지 0건",partial)
        self.assertIn("경고",partial)

    def test_false_success(self):
        with patch.object(s,"brew",return_value="ok"):
            for page,name in [("security","syft"),("containers","orbstack")]:
                key = "install-"+name
                token = s.main([page,"plan",key])["token"]
                with self.assertRaises(ValueError):
                    s.main([page,"apply",key,token])
        self.brew("install","--formula","trivy")
        (self.bin/"trivy").unlink()
        (self.bin/"trivy").symlink_to("/usr/bin/true")
        self.assertFalse(s.scanner_ready("trivy"))

    def test_clamav_targets(self):
        (self.root/"Brewfile").write_text('brew "clamav"\n')
        with patch.object(w,"run",side_effect=lambda _,*args,**kwargs:self.brew(*args)),patch.object(antivirus,"BIN",self.bin):
            w.change(self.root,"install","clamav")
            self.assertEqual(w.inspect(self.root,"clamav")["path"],str(self.bin/"clamscan"))
            with patch.object(antivirus,"active",return_value=False),patch.object(antivirus,"health",return_value=[]):
                self.assertTrue(antivirus.status()["installed"])
                (self.bin/"freshclam").unlink()
                self.assertFalse(antivirus.status()["installed"])

    def test_profile_casks(self):
        with patch.object(ops,"cask_path",side_effect=lambda name:self.apps/(ops.CASKS[name]+".app")),patch.object(ops,"HOME",self.root),patch.object(ops,"declared",return_value=True),patch.object(w,"run",side_effect=lambda _,*args,**kwargs:self.brew(*args)):
            for name in ops.CASKS:
                with self.subTest(name=name):
                    self.assertEqual(ops.cask_state(name),"설치 가능")
                    ops.cask_change(self.root,"install",name)
                    self.assertEqual(ops.cask_state(name),"MARU 관리")
