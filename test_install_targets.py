"""Exercise the same status/plan/apply actions as Swift with an isolated brew prefix."""
import json
import os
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
        self.assertNotIn("scan-trivy",actions())
        self.assertIn("scan-trivy",actions(*target))
        plan = s.main(["security","plan","scan-trivy",*target])
        self.assertIn("로컬 DB",plan["message"])
        (self.bin/"trivy").unlink()
        self.assertNotIn("scan-trivy",actions(*target))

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
