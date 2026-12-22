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

    def test_export(self):
        from tempfile import TemporaryDirectory
        from pathlib import Path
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
