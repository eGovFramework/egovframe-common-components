from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import baseline as b


class Baseline(unittest.TestCase):
    def test_allowlist(self):
        for values in (["brew","git"],["git","git"],["../git"]):
            with self.assertRaises(ValueError):
                b.validate(values,["git"])

    def test_runtime(self):
        rules = {"si":dict(required=["git"],runtimes=["node"])}
        with patch.object(b.w,"repo",side_effect=ValueError()),patch.object(b,"load",side_effect=[(rules,True),({"si":["git","gh"]},True)]),patch.object(b,"package_state",return_value=("ready","")),patch.object(b.runtime,"current",return_value={"node":"22"}),patch.object(b.runtime,"catalog",return_value={"node":dict(name="node",default=True,version="26")}):
            result = b.report("si")
            self.assertEqual(result["source"],"bundled")
            self.assertFalse(result["rows"][1]["required"])
            self.assertEqual(result["rows"][-1]["state"],"different")

    def test_public(self):
        with patch.object(b.w,"repo",side_effect=ValueError()),patch.object(b,"load",side_effect=[({"public":dict(required=["git"],runtimes=[])},True),({"public":["git"]},True)]),patch.object(b,"package_state",return_value=("unknown","")),patch.object(b.runtime,"current") as get:
            self.assertEqual(b.report("public")["rows"][0]["state"],"unknown")
            get.assert_not_called()

    def test_prior_editor_check_does_not_hide_junit_change(self):
        old = dict(schema=1,profile="personal",revision="a"*12,checks={
            "environment/ide":dict(required=False,state="missing"),
            "environment/junit":dict(required=False,state="missing")})
        new = dict(old,checks={"environment/junit":dict(required=False,state="ready")})
        self.assertEqual(b.delta(old,new),["environment/junit · 선택 누락 → 선택 확인"])

    def test_history_compares_only_local_profile_without_probe(self):
        data = dict(profile="llm",revision="a"*12,rows=[
            dict(id="mmproj",category="environment",detail="private/path",state="missing",required=True)])
        with TemporaryDirectory() as temp,patch.object(b,"EXPORTS",Path(temp).resolve()), \
                patch.object(b.ops,"stamp",side_effect=["20261201-000000-000001","20261202-000000-000001"]):
            first = Path(b.audit(data,b.audit(data)["token"])["saved"])
            first.with_suffix(".md").unlink()  # Legacy JSON-only report
            data["rows"][0]["state"]="ready"
            second = Path(b.audit(data,b.audit(data)["token"])["saved"])
            change = "environment/mmproj · 필수 누락 → 필수 확인"
            md = second.with_suffix(".md")
            self.assertIn(change,md.read_text())
            self.assertNotIn("private",md.read_text())
            self.assertEqual(md.stat().st_mode&0o077,0)
            self.assertEqual(b.json.loads(second.read_text())["changes"],[change])
            with patch.object(b,"environment",side_effect=AssertionError("unexpected live probe")):
                self.assertEqual(b.main(["public","history"]),[])
                latest,old = b.main(["llm","history"])
            self.assertEqual((latest["previous"],latest["changes"],latest["ready"]),(first.stem,[change],1))
            self.assertNotIn("markdown",old)
            self.assertEqual(old["ready"],0)

    def test_invalid_history_cannot_leak_text_into_reports(self):
        data = dict(profile="si",revision="a"*12,rows=[
            dict(id="was",category="environment",conditional=True,required=False,state="unconfigured")])
        with TemporaryDirectory() as temp,patch.object(b,"EXPORTS",Path(temp).resolve()):
            first = Path(b.audit(data,b.audit(data)["token"])["saved"])
            plan = b.audit(data)
            first.write_text(first.read_text().replace("unconfigured","private/path"))
            with self.assertRaises(ValueError):
                b.audit(data,plan["token"])
            second = Path(b.audit(data,b.audit(data)["token"])["saved"])
            latest,old = b.history("si")
            self.assertEqual(latest["required"],0)
            self.assertIn("비교할 수 없습니다",latest["changes"][0])
            self.assertNotIn("json",old)
            self.assertIn("조건 미적용",second.with_suffix(".md").read_text())
            self.assertNotIn("private",second.read_text())

    def test_markdown_collision_preserves_existing_file(self):
        data = dict(profile="public",revision="a"*12,rows=[])
        stamp = "20261202-000000-000001"
        with TemporaryDirectory() as temp,patch.object(b,"EXPORTS",Path(temp).resolve()),patch.object(b.ops,"stamp",return_value=stamp):
            existing = b.EXPORTS/"public"/(stamp+".md")
            existing.parent.mkdir()
            existing.write_text("original")
            with self.assertRaises(FileExistsError):
                b.audit(data,b.audit(data)["token"])
            self.assertEqual(existing.read_text(),"original")
            self.assertEqual(b.history("public"),[])

    def test_export(self):
        data = dict(profile="public",revision="a"*12,rows=[
            dict(id="git",category="package",detail="private/path",state="ready",required=True)])
        with TemporaryDirectory() as temp,patch.object(b,"EXPORTS",Path(temp).resolve()):
            plan = b.audit(data)
            path = Path(b.audit(data,plan["token"])["saved"])
            self.assertNotIn("private",path.read_text())
            self.assertEqual(set(b.json.loads(path.read_text())),{"schema","profile","checks","revision"})
            self.assertEqual(path.stat().st_mode&0o077,0)
            with self.assertRaises(ValueError):
                b.audit(data,plan["token"])
            data["rows"][0]["state"]="missing"
            self.assertIn("누락",b.audit(data)["changes"][0])
            data["rows"][0]["id"]="private"
            with self.assertRaises(ValueError):
                b.audit(data)
