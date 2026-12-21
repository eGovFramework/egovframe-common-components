import contextlib
import io
import json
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
        ctx = patch.multiple(net, STATE=self.root/"state", ROOT=self.root)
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

    def test_weekly_report(self):
        report = self.root/"summary.md"
        report.write_text("macOS")
        folder = net.ROOT/"antivirus/reports"
        folder.mkdir(parents=True)
        (folder/"test.txt").write_text("today\nresult\n갱신 실패 · secret\nprivate path")
        items = [{"values":{"TCP 소켓":"9"}},{"values":{}}]
        with patch.object(net,"run",return_value=(0,str(report),"")), patch.object(net,"snapshot",return_value={"TCP 소켓":"4","DNS 유형":"공인","Tailscale":"정지","Proton VPN":"미발견","IPv4":"en0","IPv6":net.UNKNOWN}), contextlib.redirect_stdout(self.output):
            net.collect("public",{"retain":2},items,True)
        self.assertIn("정기 통합",report.read_text())
        self.assertIn("9 → 4",report.read_text())
        self.assertNotIn("secret",report.read_text())
        self.assertNotIn("private path",report.read_text())
        self.assertEqual(len(json.loads((net.STATE/"public.json").read_text())),2)


if __name__ == "__main__":
    unittest.main()
