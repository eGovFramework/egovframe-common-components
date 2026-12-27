import contextlib
import io
import json
import os
import time
import antivirus as av
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import network as net


class NetworkTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        ctx = patch.multiple(net, HOME=self.root, STATE=self.root/"state", ROOT=self.root)
        ctx.start()
        self.addCleanup(ctx.stop)
        net.STATE.mkdir()
        (self.root/"docs").mkdir()
        self.spec = self.root/"docs/maru-network-v1.json"
        self.spec.write_text(json.dumps({k:dict(github=True,processNames=True,retain=2) for k in net.LABELS}))
        self.connected = (0,"연결됨\n"+str(self.root),"")
        self.output = io.StringIO()

    def test_limited_profiles_cannot_enable_external(self):
        for key in ("si","public"):
            with patch.object(net,"run",return_value=self.connected) as run, contextlib.redirect_stdout(self.output):
                net.main(["profile",key])
                for action in ("github","processes"):
                    with self.assertRaises(ValueError):
                        net.main([action])
                self.assertTrue(all(c.args[0] == net.BASE/"repositories" for c in run.call_args_list))

    def record(self, date):
        return dict(date=date, path=str(self.root/(date+".md")), weekly=False,
                    values={"IPv4":"en1"}, changes=[], notes=[])

    def test_environment_selection_uses_existing_histories_and_limits(self):
        for name, key in (("development","personal"), ("execution","si"), ("operations","public")):
            records = [self.record(f"2024-02-29 18:00:0{i} KST") for i in (2,1,0)]
            (net.STATE/(key + ".json")).write_text(json.dumps(records))
            result = io.StringIO()
            with patch.object(net,"run",return_value=self.connected), contextlib.redirect_stdout(result):
                net.main(["profile",name])
            status = json.loads(result.getvalue())
            self.assertEqual(status["profile"],key)
            self.assertEqual((net.STATE/"profile").read_text(),key)
            self.assertEqual(status["history"],records[:2])
            self.assertEqual(status["policy"]["github"],key == "personal")
            self.assertEqual(status["policy"]["processNames"],key == "personal")

    def test_status_keeps_valid_snapshots_before_applying_retention(self):
        first, second = self.record("2024-02-29 00:00:00 +0530"), self.record("2024-02-28 10:00:00")
        mixed = [None, dict(first, values={"IPv4":None}), dict(first, changes=[None]),
                 dict(first, weekly=1), dict(first, notes="bad"), first, {}, second, self.record("2024-01-01 00:00:00 UTC")]
        (net.STATE/"profile").write_text("public")
        path = net.STATE/"public.json"
        for raw, expected in (("[null]", []), ("[{", []), ("{}", []), (json.dumps(mixed), [first, second])):
            result = io.StringIO()
            with self.subTest(raw=raw), patch.object(net,"run",return_value=self.connected), contextlib.redirect_stdout(result):
                path.write_text(raw)
                net.main(["status"])
                state = json.loads(result.getvalue())
                self.assertEqual(state["profile"], "public")
                self.assertFalse(state["policy"]["github"])
                self.assertEqual(state["history"], expected)
                self.assertIn("다시 점검", state["notice"])
                self.assertEqual(path.read_text(), raw)

    def test_invalid_dates_do_not_displace_real_observations(self):
        records = [self.record("2024-02-29 23:59:59 KST"), self.record("2024-02-29 00:00:00")]
        invalid = ["2024-02-30 00:00:00","x","1900-02-29 00:00:00 UTC","2024-01-01 23:60:00",
                   "2024-1-01 00:00:00","2024-01-01 00:00:00Z"]
        raw = json.dumps([self.record(value) for value in invalid]+records)
        path = net.STATE/"personal.json"
        path.write_text(raw)
        history, notice = net.read_history("personal",2)
        self.assertEqual(history,records)
        self.assertIn("제외",notice)
        self.assertEqual(path.read_text(),raw)

    def test_invalid_zone_and_surrogate_do_not_hide_valid_history(self):
        stamp="2024-02-29 12:34:56 "
        valid=[self.record(stamp+z) for z in ("-0330","+03","GMT+05:30","UTC-00:44:30")]
        bad=[self.record(stamp+z) for z in ("+9999","+","+2400","+0360","UTC-02:90")]
        bad.extend(dict(valid[0],**fields) for fields in (
            dict(notes=["\ud800"]),dict(changes=["\udfff"]),dict(values={"\ud800":"yes"}),
            dict(values={"IPv4":"\ud800"}),dict(path="\ud800")))
        path=net.STATE/"personal.json"
        raw=json.dumps(bad+valid)
        path.write_text(raw)
        with patch.object(net,"run",return_value=self.connected),contextlib.redirect_stdout(self.output):
            net.main(["status"])
        result=json.loads(self.output.getvalue().encode())
        self.assertEqual(result["history"],valid[:2])
        self.assertIn("제외",result["notice"])
        self.assertEqual(net.read_history("personal",4)[0],valid)
        self.assertEqual(path.read_text(),raw)

    def test_invalid_profile_encoding_requires_explicit_reselection(self):
        path = net.STATE/"profile"
        path.write_bytes(b"\xff")
        with patch.object(net,"run",return_value=self.connected) as run, contextlib.redirect_stdout(self.output):
            for action in ("status","scope","github"):
                with self.assertRaisesRegex(ValueError,"프로필"):
                    net.main([action])
            run.assert_not_called()
            self.assertEqual(path.read_bytes(),b"\xff")
            net.main(["profile","operations"])
        self.assertEqual(json.loads(self.output.getvalue())["profile"],"public")

    def test_collect_recovers_unreadable_history(self):
        (net.STATE/"profile").write_text("public")
        path = net.STATE/"public.json"
        report = self.root/"report.md"
        previous = self.record("2024-02-29 12:00:00 UTC")
        def run(*args, **kwargs):
            if args[0] == net.BASE/"repositories":
                return self.connected
            if args[0] == net.BASE/"security-report":
                return 0,str(report),""
            return -1,"",""
        for raw in ("[null]", "[{", json.dumps([None,previous])):
            with self.subTest(raw=raw), patch.object(net,"run",side_effect=run), \
                    patch.object(net.shutil,"which",return_value=None), contextlib.redirect_stdout(self.output):
                path.write_text(raw)
                report.write_text("default.inet=en0\n")
                net.main(["collect"])
                history = json.loads(path.read_text())
                self.assertEqual(history[0]["values"]["IPv4"], "en0")
                self.assertIn("이전 네트워크 점검 기록", report.read_text())
                if previous["date"] in raw:
                    self.assertEqual(history[1:], [previous])
                    self.assertIn("IPv4 · en1 → en0", history[0]["changes"])
                else:
                    self.assertEqual(history[1:], [])

    def test_invalid_policy_blocks_development_diagnostics(self):
        for version, names in ((2,True), (True,True), (1,1)):
            self.spec.write_text(json.dumps(dict(version=version,personal=dict(
                github=True,processNames=names,retain=30))))
            out = io.StringIO()
            with patch.object(net,"run",return_value=self.connected), contextlib.redirect_stdout(out):
                net.main(["scope"])
                self.assertEqual(out.getvalue(),"restricted\n")
                with self.assertRaises(ValueError):
                    net.main(["github"])
                self.assertEqual(net.read_profile()[1]["retain"],2)

    def test_environment_checks(self):
        values = {}
        net._environment("personal",values,{},"git=on-path\nssh=not-on-path\n")
        self.assertEqual(values,{"Git 명령":"경로에 있음","SSH 명령":"경로에 없음"})
        values = {}
        proxy = "<dictionary> {\n HTTPEnable : 0\n HTTPSEnable : 1\n HTTPSProxy : private.invalid\n ProxyAutoConfigEnable : 1\n}"
        with patch.object(net,"local",return_value=proxy):
            net._environment("si",values,{},"")
        self.assertEqual(values,{"시스템 프록시":"HTTPS · PAC"})
        with patch.object(net,"local",return_value=None):
            net._environment("si",values,{},"")
        self.assertEqual(values["시스템 프록시"],net.UNKNOWN)

    def test_unconfigured_policy_is_distinct_from_broken_connection(self):
        pending = '연결 대기\n' + str(self.root)
        for rc, output, missing in ((0,pending,True), (1,pending,False), (0,'',False), (0,'연결됨\n/missing',False)):
            with patch.object(net, 'run', return_value=(rc,output,'')):
                _, policy = net.read_profile()
            self.assertEqual(policy.get('unconfigured',False),missing)
            self.assertFalse(policy['valid'] or policy['github'] or policy['processNames'])

    def test_missing_contract(self):
        self.spec.unlink()
        with patch.object(net,"run",return_value=self.connected):
            _, policy = net.read_profile()
        self.assertFalse(policy["valid"] or policy["github"] or policy["processNames"])

    def test_diagnostics(self):
        values = {"Tailscale":"실행 중", "Proton VPN":"앱 확인 · VPN 연결", "DNS 유형":"로컬",
                  "AdGuard":"확장 활성", "IPv4":"en0", "IPv6":net.UNKNOWN}
        self.assertEqual(len(net.hints(values)),2)
        self.assertIn("VPN 연결",net.service("Proton VPN","", "(Connected) ProtonVPN","", ""))
        self.assertNotIn("VPN 연결",net.service("Proton VPN","", "(Disconnected) ProtonVPN","", "").split(" · "))
        self.assertIn("확장 활성", net.service("LuLu","com.objective-see.lulu [activated enabled]","","",""))
        self.assertEqual(net.dns_summary("nameserver[0] : 127.0.0.1"),"로컬")
        self.assertEqual(net.dns_summary(None),net.UNKNOWN)

    def test_no_peer_data(self):
        tool = {"BackendState":"Running","Peer":{"sensitive":{}},"ExitNodeStatus":{"ID":"sensitive"}}
        with patch.object(net.shutil,"which",return_value="tailscale"), patch.object(net,"run",return_value=(0,json.dumps(tool),"")):
            self.assertEqual(net.tailscale(),"실행 중 · 출구 노드 사용")
        with patch.object(net,"run",return_value=(0,"p99\ncsensitive\nf1\nf2\n","")):
            self.assertEqual(net.sockets(),{"total":2})
            self.assertEqual(net.sockets(True),{"sensitive":2})

    def test_ssh_status(self):
        with patch.object(net,"run",side_effect=[(0,"",""),(1,"","Hi USER! You've successfully authenticated")]):
            self.assertEqual(net.github(),"GitHub API · 인증 성공\nSSH · 인증 성공")

    def latest(self):
        out = io.StringIO()
        with patch.object(net,"run",side_effect=AssertionError("unexpected diagnostics")), contextlib.redirect_stdout(out):
            net.main(["latest"])
        return out.getvalue()

    def test_latest_missing(self):
        net.STATE.rmdir()
        self.assertEqual(self.latest(), "")
        self.assertFalse(net.STATE.exists())

    def test_weekly_report(self):
        logs = self.root/"Library/Logs/dotfiles-security"
        logs.mkdir(parents=True)
        report = logs/time.strftime("%Y%m%d-%H%M%S.abcdef.md")
        report.write_text("# Mac 보안 설정 점검\n\n" + time.strftime("%Y-%m-%d %H:%M:%S %Z") + "\ndefault.inet=en0\n")
        folder = net.ROOT/"antivirus/reports"
        folder.mkdir(parents=True)
        (folder/"20240229-test.txt").write_text("today\nresult\n갱신 실패 · secret\nprivate path")
        items = [self.record("2024-02-29 12:00:00 UTC"), self.record("2024-02-28 12:00:00 UTC")]
        items[0]["values"]["TCP 소켓"] = "9"
        def run(*args, **kwargs):
            if args[0] == net.BASE/"security-report":
                return 0,str(report),""
            if args[-1] == "network-health":
                return 0,"\n".join(av._network_health()),""
            if args[-1] == "--getglobalstate":
                return 0,"Firewall is disabled. (State = 0)",""
            if args[0] == "/usr/sbin/lsof":
                return 0,"f1\nf2\nf3\nf4\n",""
            return -1,"",""
        with patch.object(net,"run",side_effect=run), patch.object(net.shutil,"which",return_value=None), \
                patch.multiple(av,HOME=self.root,ROOT=folder.parent,REPORTS=folder,DB=folder.parent/"db"), \
                contextlib.redirect_stdout(self.output):
            net.collect("public",{"retain":2,"valid":True},items,True)
        self.assertIn("정기 통합 점검 · 운영환경",report.read_text())
        self.assertIn("macOS 앱 방화벽이 꺼져",report.read_text())
        self.assertIn("예정된 변경인지 확인하세요: IPv4",report.read_text())
        self.assertIn("최근 ClamAV 기록 · today · result · 서명 갱신 실패",report.read_text())
        self.assertIn("IPv4 · en0",report.read_text())
        self.assertIn("9 → 4",report.read_text())
        self.assertNotIn("secret",report.read_text())
        self.assertNotIn("private path",report.read_text())
        self.assertEqual(len(json.loads((net.STATE/"public.json").read_text())),2)
        self.assertEqual(self.latest(),"")
        (net.STATE/"profile").write_text("public")
        self.assertEqual(self.latest(),str(report)+"\n")
        with patch.object(net.time, "time", return_value=time.time()+301):
            self.assertEqual(self.latest(),"")
        moved = report.rename(self.root/"moved")
        report.symlink_to(moved)
        self.assertEqual(self.latest(),"")
        report.unlink()
        os.mkfifo(report)
        self.assertEqual(self.latest(),"")
        report.unlink()
        moved.rename(report)
        history = net.STATE/"public.json"
        for field in ("changes", "notes", "values"):
            with self.subTest(field=field):
                history.write_text(json.dumps([dict(items[0], **{field:None})]))
                records, notice = net.read_history("public", 2)
                self.assertEqual(records, [])
                self.assertIn("손상", notice)
                self.assertEqual(self.latest(), "")
        items[0]["date"] = "2001-01-01 00:00:00 UTC"
        history.write_text(json.dumps(items))
        self.assertEqual(self.latest(),"")
        history.write_text("{")
        self.assertEqual(self.latest(),"")


if __name__ == "__main__":
    unittest.main()
