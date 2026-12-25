import json
import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import baseline
import ops
import package_catalog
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

    def stale_omp(self):
        binary = w.STATE/"mise/installs/github-can1357-oh-my-pi/19.8.6/omp"
        binary.parent.mkdir(parents=True)
        binary.touch(mode=0o700)
        w.LINK.symlink_to(binary)
        w.receipt("omp").write_text(json.dumps(dict(version="19.8.9",slot="19.8.6",file=w.fingerprint(binary))))
        binary.write_bytes(b"replacement")
        return w.BundledProfile("personal",["omp"])

    def test_self_updated_omp_is_installed_but_not_owned(self):
        root = self.stale_omp()
        original = w.receipt("omp").read_bytes()
        profiles = {key:["omp"] for key in ops.PROFILES}
        context = root, profiles, {key:dict(required=[]) for key in profiles}
        def run(args, **kwargs):
            if args[0] == "/usr/bin/codesign":
                return subprocess.CompletedProcess(args, 0)
            self.assertEqual(args, [w.LINK.resolve(), "--version"])
            return subprocess.CompletedProcess(args, 0, b"omp/19.8.14\n")
        with patch.object(w.subprocess,"run",side_effect=run):
            row = ops.plan(root,"personal")["rows"][0]
            self.assertEqual((row["presence"],row["version"],row["status"]),
                             ("installed","19.8.14","설치 기록 확인 필요"))
            self.assertFalse(row["install"] or row["remove"])
            self.assertEqual(baseline.package_state("omp",root),("ready","19.8.14 · 설치 기록 확인 필요"))
            catalog = package_catalog.describe(context,"personal","omp")
            self.assertEqual((catalog["state"],catalog["version"],catalog["actions"]),
                             ("installed","19.8.14",["repair"]))
            for action in ("install","update","remove"):
                with self.assertRaises(ValueError):
                    w.change(root,action,"omp")
        self.assertEqual(w.receipt("omp").read_bytes(),original)
        self.assertTrue(w.LINK.is_file())

    def test_stale_omp_never_runs_unverified_replacement_or_reports_receipt_version(self):
        root = self.stale_omp()
        with patch.object(w.subprocess,"run",side_effect=subprocess.CalledProcessError(1,"codesign")) as run:
            row = ops.plan(root,"personal")["rows"][0]
            self.assertEqual(run.call_args.args[0][0],"/usr/bin/codesign")
            self.assertEqual((row["presence"],row["version"]),("unknown",None))
        w.LINK.unlink()
        self.assertEqual(w.inspect(root,"omp")["version"],"")
        self.assertEqual(baseline.package_state("omp",root)[0],"unknown")

    def fake_brew(self, brew, op, *args, **kwargs):
        self.assertEqual(brew, w.BREW)
        name = args[-1]
        link = self.root/"bin"/name
        if op == "uses":
            return ""
        if op == "uninstall":
            shutil.rmtree(w.CELLAR / "herdr")
            link.unlink()
        else:
            binary = w.CELLAR/name/op/"bin"/name
            binary.parent.mkdir(parents=True, exist_ok=True)
            binary.write_text("fixture")
            binary.chmod(0o755)
            link.unlink(missing_ok=True)
            link.symlink_to(binary)

    def test_terminals(self):
        folder = w.STATE.parent/"terminal"
        folder.mkdir()
        with patch.object(w,"run") as run, patch.object(w,"repo",return_value=self.root), patch.object(w.shutil,"which",return_value="/tmp/omp"), patch.object(w,"focus_herdr"):
            w.open_tool("omp","terminal")
            self.assertTrue((folder/"omp.command").is_file())
            (folder/"Maru.plist").write_bytes(w.plistlib.dumps({"name":"test"}))
            (folder/"Maru.conf").touch()
            w.open_tool("herdr","terminal")
            self.assertIn(str(self.root),w.plistlib.loads((folder/"herdr.terminal").read_bytes())["CommandString"])
            with patch.object(Path,"is_file",return_value=True):
                w.open_tool("omp","ghostty")
            self.assertIn("--config-file="+str(folder/"Maru.conf"),run.call_args.args)
            with patch.object(w,"focus_herdr",side_effect=AssertionError("기본 세션으로 연결됨")):
                w.launch_terminal("herdr","terminal",self.root,"/tmp/herdr",spaces=True)
                self.assertIn("--session maru-spaces",w.plistlib.loads((folder/"maru-spaces.terminal").read_bytes())["CommandString"])
                with patch.object(Path,"is_file",return_value=True):
                    w.launch_terminal("herdr","ghostty",self.root,"/tmp/herdr",spaces=True)
                self.assertEqual(run.call_args.args[-2:],("--session","maru-spaces"))
            with self.assertRaises(ValueError):
                w.open_tool("omp","unknown")

    def test_running_herdr_gets_one_omp_shell_without_overwriting_existing_panes(self):
        local = self.root/".local/bin/omp"
        local.parent.mkdir(parents=True)
        local.symlink_to(self.root/"versioned-omp")
        local.resolve().touch(mode=0o700)
        (self.root/"bin/omp").touch(mode=0o700)
        panes = [dict(workspace_id="w1",tab_id="old",terminal_id="old",cwd=str(self.root))]
        tabs = []
        def call(binary, group, action, *args):
            if (group,action)==("workspace","list"):
                return json.dumps(dict(result=dict(workspaces=[dict(workspace_id="w1")])))
            if (group,action)==("pane","list"):
                return json.dumps(dict(result=dict(panes=panes)))
            if (group,action)==("workspace","focus"):
                return ""
            if (group,action)==("tab","create"):
                tabs.append(args)
                pane = dict(pane_id="p2",workspace_id="w1",tab_id="new",terminal_id="new",cwd=str(self.root))
                panes.append(pane)
                return json.dumps(dict(result=dict(root_pane=pane)))
            if (group,action)==("pane","report-metadata"):
                key,value = args[-1].split("=")
                panes[-1]["tokens"] = {key:value}
                return ""
            self.assertEqual((group,action,args),("tab","focus",("new",)))
            return ""
        with patch.object(w,"run",side_effect=call):
            w.focus_herdr("/bin/herdr",self.root)
            w.focus_herdr("/bin/herdr",self.root)
        self.assertEqual(len(tabs),1)
        path = tabs[0][tabs[0].index("--env")+1].split("=",1)[1]
        self.assertEqual(shutil.which("omp",path=path),str(local))
        self.assertTrue(path.endswith(os.environ["PATH"]))
        self.assertNotIn("tokens",panes[0])

    def test_profile_runs_both_tools_in_shell(self):
        folder = w.STATE.parent/"terminal"
        folder.mkdir()
        (folder/"Maru.plist").write_bytes(w.plistlib.dumps({"name":"test"}))
        root = self.root/"project ' $(false)"
        root.mkdir()
        for name in ("herdr","omp"):
            tool = self.root/"bin"/name
            tool.write_text("#!/bin/sh\npwd\n")
            tool.chmod(0o755)
            with patch.object(w,"repo",return_value=root), patch.object(w,"run") as launch, patch.object(w,"focus_herdr"):
                w.open_tool(name,"terminal")
                profile = w.plistlib.loads(launch.call_args.args[-1].read_bytes())
            self.assertFalse(profile["RunCommandAsShell"])
            self.assertTrue(profile["CommandString"].startswith("/usr/bin/env "))
            result = subprocess.run(["/bin/zsh","-f","-c",profile["CommandString"]],check=True,capture_output=True,text=True)
            self.assertEqual(result.stdout.strip(),str(root))

    def test_required(self):
        for name in w.REQUIRED:
            (self.root/"Brewfile").write_text(f'brew "{name}"\n')
            with patch.object(w, "run", self.fake_brew):
                for op in ("install", "update"):
                    w.change(self.root,op,name)
                    self.assertEqual(w.inspect(self.root,name)["status"],"Homebrew 관리")
                    self.assertEqual(baseline.package_state(name,self.root),("ready","Homebrew 관리"))
                with self.assertRaisesRegex(ValueError,"필수"):
                    w.change(self.root,"remove",name)
                self.assertFalse(w.receipt(name).exists())

    def test_unlinked_required_tool_is_not_ready(self):
        (w.CELLAR/"gh").mkdir(parents=True)
        self.assertEqual(baseline.package_state("gh",self.root)[0],"missing")
        binary = w.install_target("gh")
        binary.touch()
        self.assertEqual(baseline.package_state("gh",self.root)[0],"missing")
        binary.chmod(0o755)
        self.assertEqual(baseline.package_state("gh",self.root),("ready","외부 관리"))

    def test_lifecycle(self):
        with patch.object(w, "repo", return_value=self.root), patch.object(w, "run", self.fake_brew):
            for action in ["install", "update", "remove", "install", "remove"]:
                w.packages([action, "herdr"])
            with self.assertRaises(ValueError):
                w.packages(["remove", "herdr"])
            self.assertFalse(w.receipt("herdr").exists())

    def test_foreign_and_changed(self):
        name = "herdr"
        link = self.root/"bin"/name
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
