import io
import json
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch
import portfolio as p


class Inventory(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.project = self.home/"Developer/si/api"
        self.project.mkdir(parents=True)
        override = patch.multiple(p.w,HOME=self.home,STATE=self.home/"state/packages")
        override.start()
        self.addCleanup(override.stop)
        connected = patch("essential.connected",return_value=None)
        self.connected = connected.start()
        self.addCleanup(connected.stop)

    def test_registered_paths_do_not_admit_siblings_or_replacements(self):
        path = self.home/"외부"/"api"
        (path/".git").mkdir(parents=True)
        (path.parent/"private"/".git").mkdir(parents=True)
        p.record_clone(path,"si",path)
        self.connected.return_value = path
        self.assertEqual(list(p.candidates(["si","personal"])),[("si",path)])
        self.assertEqual(p.project_group(path),"si")
        self.assertEqual(list(p.candidates(["personal"])),[])
        self.connected.return_value = None
        path.rename(path.parent/"moved")
        (path/".git").mkdir(parents=True)
        self.assertEqual(p.project_group(path),"")
        self.assertEqual(list(p.candidates(["si"])),[])

    def test_linked_essential_outside_workspace(self):
        path = self.home/".local/share/chezmoi"
        (path/".git").mkdir(parents=True)
        self.connected.return_value = path
        self.assertEqual(list(p.candidates(["personal"])),[("personal",path)])
        self.assertEqual(p.project_group(path),"personal")

    def test_custom_location(self):
        import studio
        folder = self.home/"외부 작업"
        folder.mkdir()
        self.assertTrue(studio.main(["root","set",str(folder)])["custom"])
        self.assertEqual(p.project_root(),folder)
        (folder/"si/app").mkdir(parents=True)
        (folder/"si/app/package.json").touch()
        self.assertEqual(list(p.candidates(["si"])),[("si",folder/"si/app")])
        with patch.object(studio,"policy",return_value={"projects":["si"]}):
            self.assertIn(str(folder/"si"),studio.main(["projects"])["rows"][0]["detail"])
        folder.rename(self.home/"detached")
        with self.assertRaises(ValueError):
            p.project_root()
        self.assertFalse(studio.main(["root","reset"])["custom"])
        self.assertTrue(self.project.exists())

    def test_broken_location_requires_explicit_recovery(self):
        import studio
        path = self.home/".config/maru/projects.json"
        path.parent.mkdir(parents=True)
        for raw in ('{"version":1,"root":', '[]', '{"version":true,"root":"/"}'):
            with self.subTest(raw=raw):
                path.write_text(raw)
                with self.assertRaisesRegex(ValueError,"프로젝트 설정.*maru studio root reset"):
                    studio.main(["root"])
                self.assertEqual(path.read_text(),raw)
                self.assertEqual(studio.main(["root","reset"]),dict(root=str(self.home/"Developer"),custom=False))
                self.assertFalse(path.exists())
                self.assertTrue(self.project.exists())

    def test_invalid_location(self):
        alias = self.home/"alias"
        alias.symlink_to(self.project)
        for path in [alias,self.home,Path("/"),self.home/"missing",Path("relative")]:
            with self.assertRaises(ValueError):
                p.location(["set",str(path)])
        (self.project/"public").symlink_to(self.home)
        with self.assertRaises(ValueError):
            p.location(["set",str(self.project)])

    def test_stack(self):
        (self.project/"pom.xml").write_text("org.egovframe spring-boot <java.version>17</java.version>")
        (self.project/".nvmrc").write_text("24")
        with patch.object(p.runtime,"current",return_value={"java":"temurin-21.0","node":"24.1"}):
            item = p.inventory(["si"])["projects"][0]
        self.assertTrue({"Maven","Spring Boot","eGovFrame"}<=set(item["stack"]))
        self.assertTrue(item["attention"])
        self.assertIn("홈 일치",str(item["notes"]))

    def cached_inventory(self,previous=None,active=None):
        saved = {row["stackKey"]:dict(stack=row["stack"],notes=row["notes"])
                 for row in previous["projects"] if "stackKey" in row} if previous else {}
        with patch.dict(p.os.environ,{"MARU_INVENTORY_CACHE":"1"}), \
             patch.object(p.sys,"stdin",buffer=io.BytesIO(json.dumps(saved).encode())), \
             patch.object(p.runtime,"current",return_value=active or {}):
            return p.inventory(["si"])

    def test_cached_stack_rechecks_project_identity_and_runtime(self):
        manifest = self.project/"package.json"
        manifest.write_text('{"engines":{"node":"22"}}')
        first = self.cached_inventory(active={"node":"22.0"})
        self.assertFalse(first["projects"][0]["attention"])
        (self.project/"build").mkdir()
        with patch.object(p.runtime,"inspect",side_effect=AssertionError("unchanged marker")):
            self.assertEqual(first,self.cached_inventory(first,{"node":"22.0"}))
        second = self.cached_inventory(first,{"node":"24.0"})
        self.assertTrue(second["projects"][0]["attention"])
        replacement = self.home/"replacement"
        replacement.write_text('{"engines":{"node":"24"}}')
        replacement.replace(manifest)
        third = self.cached_inventory(second,{"node":"24.0"})
        self.assertFalse(third["projects"][0]["attention"])
        (self.project/"main.swift").touch()
        fourth = self.cached_inventory(third,{"node":"24.0"})
        self.assertIn("Swift",fourth["projects"][0]["stack"])
        self.project.rename(self.home/"removed")
        self.project.symlink_to(self.home/"removed")
        self.assertEqual(self.cached_inventory(fourth)["projects"],[])

    def test_cached_wrapper_and_watch_scope(self):
        (self.project/"build.gradle").touch()
        (self.project/"gradlew").touch()
        wrapper = self.project/"gradle/wrapper/gradle-wrapper.properties"
        wrapper.parent.mkdir(parents=True)
        wrapper.write_text("gradle-8.0")
        outside = self.home/"other/app"
        (outside/".git").mkdir(parents=True)
        p.record_clone(outside,"si",outside)
        self.connected.return_value = self.home/"private"
        (self.connected.return_value/".git").mkdir(parents=True)
        first = self.cached_inventory()
        self.assertEqual(first["watch"]["groups"],[str(self.project.parent)])
        self.assertEqual(first["watch"]["external"],[str(outside)])
        self.assertIn("gradle-8.0",str(first["projects"][0]["notes"]))
        wrapper.write_text("gradle-8.11")
        second = self.cached_inventory(first)
        self.assertIn("gradle-8.11",str(second["projects"][0]["notes"]))
        outside.rename(outside.parent/"old")
        (outside/".git").mkdir(parents=True)
        third = self.cached_inventory(second)
        self.assertEqual(third["watch"]["external"],[])
        self.assertEqual([row["path"] for row in third["projects"]],[str(self.project)])

    def test_non_git_project_and_local_overview(self):
        import project_overview as overview
        (self.project/"도구.csproj").write_text("<Project/>")
        (self.project/"TODO.md").write_text("- [ ] 구현\n- [x] 설계\n")
        (self.project/"app.swift").write_text("// FIXME: 수정\n")
        with patch.object(p.runtime,"current",return_value={}):
            item = p.inventory(["si"])["projects"][0]
            self.assertTrue({".NET","Swift"} <= set(item["stack"]))
            summary = overview.summary(overview.selected(str(self.project)))
        self.assertEqual(summary["todos"],2)
        self.assertEqual(summary["tasks"],0)
        self.assertGreaterEqual(summary["required"],summary["ready"])
        alias = self.project.parent/"다른 위치"
        alias.symlink_to(self.project)
        for path in [alias,self.project.parent,self.home]:
            with self.assertRaises(ValueError):
                overview.selected(str(path))

    def test_standalone_test_and_make_projects(self):
        import project_check
        import project_tasks
        make = self.project.parent/"builder"
        make.mkdir()
        (self.project/"test_local.py").write_text("# TODO: 테스트 보강\n")
        (make/"Makefile").write_text("# TODO: 빌드 확인\ntest:\n\ttrue\n")
        inventory = self.cached_inventory()
        stacks = {row["path"]:row["stack"] for row in inventory["projects"]}
        self.assertEqual(stacks,{str(self.project):["Python"],str(make):["Make"]})
        self.assertIn(".py",inventory["watch"]["extensions"])
        self.assertIn("makefile",inventory["watch"]["markers"])
        for folder,title,source in ((self.project,"테스트 보강","test_local.py"),
                                    (make,"빌드 확인","Makefile")):
            with self.subTest(project=folder.name),patch.object(project_check.shutil,"which",return_value=None):
                rows = project_tasks.command(["list",str(folder)])["rows"]
                self.assertEqual([r["title"] for r in rows],[title])
                checks = project_check.inspect(folder,{})
                self.assertIn(source,[c["source"] for c in checks["commands"] if c["kind"]=="테스트"])

        (self.project/"test_local.py").unlink()
        (make/"Makefile").unlink()
        self.assertEqual(self.cached_inventory(inventory)["projects"],[])
        for folder in (self.project,make):
            with self.assertRaises(ValueError):
                project_tasks.command(["list",str(folder)])

    def test_standalone_markers_only_at_project_root(self):
        (self.project/"helper.py").touch()
        (self.project/".hidden_test.py").touch()
        nested = self.project/"Sources"
        nested.mkdir()
        for name in ("test_local.py","Makefile"):
            (nested/name).touch()
            (self.project/name).symlink_to(nested/name)
        (self.project/"local_test.py").mkdir()
        (self.project/"GNUmakefile").mkdir()
        self.assertEqual(self.cached_inventory()["projects"],[])
        for name,label in (("other_test.py","Python"),("makefile","Make"),("GNUmakefile","Make")):
            folder = self.project.parent/name
            folder.mkdir()
            (folder/name).touch()
            with self.subTest(marker=name):
                self.assertIn(label,next(row["stack"] for row in self.cached_inventory()["projects"]
                                         if row["path"]==str(folder)))

    def test_sources_folder_labels_only_known_projects(self):
        source = self.project/"Sources/App/Main.swift"
        source.parent.mkdir(parents=True)
        source.touch()
        self.assertEqual(self.cached_inventory()["projects"],[])
        (self.project/"package.json").write_text("{}")
        first = self.cached_inventory()
        self.assertTrue({"Node","Swift"} <= set(first["projects"][0]["stack"]))
        (source.parent/"helper.c").touch()
        self.assertIn("C",self.cached_inventory(first)["projects"][0]["stack"])

    def test_boundary(self):
        (self.project/"pom.xml").touch()
        (self.project.parent/"alias").symlink_to(self.project)
        self.assertEqual(len(list(p.candidates(["si"]))),1)
        with self.assertRaises(ValueError):
            list(p.candidates([".."]))

    def test_branch(self):
        p.w.run("/usr/bin/git","init","-b","main",self.project)
        self.assertEqual(p.branch(self.project),"main")

    def test_primary_commit_and_tracking_without_linked_worktrees(self):
        def git(*args):
            return p.w.run("/usr/bin/git","-C",self.project,"-c","user.name=Test",
                           "-c","user.email=test@example.invalid",*args)
        git("init","-b","main")
        git("commit","--allow-empty","-m","base")
        git("branch","origin")
        git("branch","--set-upstream-to=origin","main")
        git("commit","--allow-empty","-m","next")
        commit = git("rev-parse","HEAD").strip()[:8]
        with patch.object(p,"local_git",wraps=p.local_git) as probes:
            row = p.describe(("si",self.project),{})
            self.assertEqual(row["branch"],"main · 앞섬 1")
            self.assertEqual(row["worktrees"],[dict(path=str(self.project),branch="main",commit=commit,
                                                    primary=True,locked=False,prunable=False)])
            self.assertEqual(probes.call_count,1)
        git("checkout","--detach")
        row = p.describe(("si",self.project),{})
        self.assertEqual(row["branch"],"분리된 HEAD "+commit)
        self.assertEqual(row["worktrees"][0]["commit"],commit)

    def test_project_worktrees(self):
        def git(*args):
            p.w.run("/usr/bin/git", "-C", self.project, "-c", "user.name=Test",
                    "-c", "user.email=test@example.invalid", *args)

        git("init","-b","main")
        git("commit","--allow-empty","-m","initial")
        sibling = self.project.parent/"기능 개발"
        detached = self.home/"outside"/"detached"
        missing = self.home/"missing"
        git("worktree","add","-b","feature/login",sibling)
        git("worktree","lock","--reason","keep",sibling)
        git("worktree","add","--detach",detached)
        git("worktree","add","-b","stale",missing)
        missing.rename(self.home/"moved")
        with patch.object(p.runtime,"current",return_value={}):
            projects = p.inventory(["si"])["projects"]
        self.assertEqual([x["path"] for x in projects],[str(self.project)])
        trees = {t["path"]:t for t in projects[0]["worktrees"]}
        self.assertEqual(len(trees),4)
        self.assertTrue(trees[str(self.project)]["primary"])
        self.assertEqual(trees[str(sibling)]["branch"],"feature/login")
        self.assertTrue(trees[str(sibling)]["locked"])
        self.assertEqual(trees[str(detached)]["branch"],"분리된 HEAD")
        self.assertTrue(trees[str(missing)]["prunable"])
        self.assertTrue((self.home/"moved"/".git").exists())

    def test_decomposed_project_root(self):
        import unicodedata
        folder = self.home/unicodedata.normalize("NFD","한글 프로젝트")/"si"
        folder.mkdir(parents=True)
        main = folder/"sample"
        p.w.run("/usr/bin/git","init","-b","main",main)
        p.w.run("/usr/bin/git","-C",main,"-c","user.name=Test","-c","user.email=test@example.invalid",
                "commit","--allow-empty","-m","first")
        p.w.run("/usr/bin/git","-C",main,"worktree","add","-b","feature/example",folder/"별도 작업")
        rows = p.grouped([p.describe(("si",d),{}) for d in folder.iterdir()])
        self.assertEqual(len(rows),1)
        self.assertEqual(len(rows[0]["worktrees"]),2)

    def test_worktree_failure_is_local(self):
        (self.project/".git").mkdir()
        with patch.object(p.runtime,"current",return_value={}):
            row = p.inventory(["si"])["projects"][0]
        self.assertTrue(row["worktreeError"])
        self.assertEqual(row["worktrees"],[])
