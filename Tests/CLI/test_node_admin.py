"""Exercise the operator transaction in a private tree, never a real account or job."""
import hashlib
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
import os
from pathlib import Path
import plistlib
from subprocess import CompletedProcess
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch


loader = SourceFileLoader("node_admin", str(Path(__file__).resolve().parents[2] / "scripts/node-service.command"))
admin = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(admin)


class NodeAdminTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.owner = os.getuid(), os.getgid()
        self.job = None
        self.mutations = []
        self.start_exit = 0
        self.acl = ""
        self.print_error = False
        self.free = 100 * 1024 * 1024
        original = admin.secure
        for ctx in (
            patch.multiple(admin, ADMIN=root / "private", BASE=root / "data", BINARY=root / admin.LABEL,
                           PLIST=root / (admin.LABEL + ".plist"), LEAF=hashlib.sha256(b"product").hexdigest(),
                           run=self.system,
                           secure=lambda path, mode, *, directory=False, owner=self.owner:
                               original(path, mode, directory=directory, owner=owner)),
            patch.object(admin.shutil, "disk_usage", lambda _: SimpleNamespace(free=self.free)),
            patch.object(admin.os, "chown", side_effect=AssertionError("unexpected ownership change")),
        ):
            ctx.start()
            self.addCleanup(ctx.stop)
        admin.ADMIN.mkdir(mode=0o700)
        self.source = admin.ADMIN / "MaruNodeProbe"
        self.source.write_bytes(b"original")
        self.source.chmod(0o700)
        self.state = admin.BASE / "state"
        self.state.mkdir(parents=True)
        admin.BASE.chmod(0o755)
        self.state.chmod(0o755)
        self.epoch = admin.BASE / "recovery"
        self.initial = admin.recovery_id()
        self.epoch.write_bytes(self.initial)
        self.epoch.chmod(0o644)
        (self.state / "budget.json").write_bytes(b"latched")
        (self.state / "report.json").write_bytes(b"last observation")

    def system(self, tool, *args):
        def result(code=0, out="", err=""):
            return CompletedProcess([], code, out, err)

        if tool == "/bin/ls":
            return result(out="metadata\n" + self.acl)
        if tool == "/usr/bin/codesign":
            probe = args[-1].read_bytes()
            if args[0] == "--verify":
                return result(int(probe == b"wrong identifier"))
            Path(args[1].split("=", 1)[1] + "0").write_bytes(b"foreign" if probe == b"other signer" else b"product")
            return result()
        self.assertEqual(tool, "/bin/launchctl")
        if args == ("print", "system/" + admin.LABEL):
            if self.print_error:
                return result(1, err="permission denied")
            if self.job is None:
                return result(113, err="Could not find service " + admin.LABEL)
            return result(out="system/" + admin.LABEL + " = {\n" + self.job + "\n}")
        self.assertEqual(args[1:], ("system", admin.PLIST))
        self.mutations.append(args[0])
        if args[0] == "bootout":
            self.job = None
        else:
            self.assertEqual(args[0], "bootstrap")
            self.job = (f"\tpath = {admin.PLIST}\n\tprogram = {admin.BINARY}\n\tstate = not running\n"
                        f"\tlast exit code = {self.start_exit}")
        return result()

    def install(self):
        admin.deploy("install", self.owner)
        self.source.write_bytes(b"replacement")
        self.mutations.clear()

    def test_unattended_job_runs_only_fixed_low_privilege_probe(self):
        self.install()
        job = plistlib.loads(admin.PLIST.read_bytes())
        self.assertEqual(job["Label"], "local.maru.workbench.node")
        self.assertEqual(job["ProgramArguments"], [str(admin.BINARY)])
        self.assertEqual((job["UserName"], job["GroupName"]), ("_marunode", "_marunode"))
        self.assertTrue(job["RunAtLoad"])
        self.assertEqual((job["StartInterval"], job["ThrottleInterval"]), (60, 30))
        self.assertFalse({"KeepAlive", "Sockets", "MachServices", "EnvironmentVariables", "Program"} & job.keys())
        self.assertEqual(admin.BINARY.stat().st_mode & 0o7777, 0o755)
        self.assertEqual(admin.PLIST.stat().st_mode & 0o7777, 0o644)

    def test_untrusted_or_out_of_space_update_never_stops_original(self):
        self.install()
        for content, space in ((b"wrong identifier", self.free), (b"other signer", self.free), (b"new", 0)):
            with self.subTest(content=content), self.assertRaises(ValueError):
                self.source.write_bytes(content)
                self.free = space
                admin.deploy("update", self.owner)
        self.assertEqual(self.mutations, [])
        self.assertEqual(admin.BINARY.read_bytes(), b"original")
        self.assertFalse((admin.ADMIN / "pending").exists())

    def test_reject_link_writable_input_and_acl_grant(self):
        self.install()
        self.source.chmod(0o722)
        with self.assertRaises(ValueError):
            admin.deploy("update", self.owner)
        self.source.chmod(0o700)
        elsewhere = self.source.with_name("link")
        os.link(self.source, elsewhere)
        with self.assertRaises(ValueError):
            admin.deploy("update", self.owner)
        self.source.unlink()
        self.source.symlink_to(elsewhere)
        with self.assertRaises(ValueError):
            admin.deploy("update", self.owner)
        self.acl = " 0: group:everyone allow write\n"
        with self.assertRaises(ValueError):
            admin.deploy("remove", self.owner)
        self.assertEqual(self.mutations, [])
        self.assertEqual(elsewhere.read_bytes(), b"replacement")

    def test_unknown_foreign_or_running_job_and_modified_plist_are_not_removed(self):
        self.install()
        original = self.job
        for fields in (original.replace(str(admin.PLIST), "/other.plist"),
                       original.replace("not running", "running"), original + "\n\tpid = 45"):
            self.job = fields
            with self.assertRaises(ValueError):
                admin.deploy("remove", self.owner)
        self.job = original
        self.print_error = True
        with self.assertRaises(ValueError):
            admin.deploy("remove", self.owner)
        self.print_error = False
        spec = plistlib.loads(admin.PLIST.read_bytes())
        spec["UserName"] = "root"
        admin.PLIST.write_bytes(plistlib.dumps(spec))
        with self.assertRaises(ValueError):
            admin.deploy("remove", self.owner)
        self.assertEqual(self.mutations, [])
        self.assertEqual(admin.BINARY.read_bytes(), b"original")

    def test_failed_first_observation_undoes_new_install_and_restores_old_update(self):
        self.start_exit = 77
        with self.assertRaisesRegex(ValueError, "복구했습니다"):
            admin.deploy("install", self.owner)
        self.assertFalse(admin.PLIST.exists() or admin.BINARY.exists())
        self.assertIsNone(self.job)
        self.start_exit = 0
        self.install()
        self.start_exit = 74
        with self.assertRaisesRegex(ValueError, "복구했습니다"):
            admin.deploy("update", self.owner)
        self.assertEqual(admin.BINARY.read_bytes(), b"original")
        self.assertIsNotNone(self.job)
        self.assertEqual(self.epoch.read_bytes(), self.initial)
        self.assertEqual((self.state / "report.json").read_bytes(), b"last observation")

    def test_power_interruption_blocks_new_operations_and_recovery_refuses_foreign_content(self):
        self.install()
        with patch.object(admin, "bootstrap", side_effect=SystemExit), self.assertRaises(SystemExit):
            admin.deploy("update", self.owner)
        self.assertEqual(admin.BINARY.read_bytes(), b"replacement")
        with self.assertRaisesRegex(ValueError, "recover"):
            admin.deploy("remove", self.owner)
        admin.BINARY.write_bytes(b"unknown")
        with self.assertRaises(ValueError):
            admin.deploy("recover", self.owner)
        self.assertEqual(admin.BINARY.read_bytes(), b"unknown")
        self.assertIsNone(self.job)
        admin.BINARY.write_bytes(b"replacement")
        admin.deploy("recover", self.owner)
        self.assertEqual(admin.BINARY.read_bytes(), b"original")
        self.assertIsNotNone(self.job)
        self.assertFalse((admin.ADMIN / "pending").exists())

    def test_operator_approval_alone_rotates_recovery_without_touching_worker_data(self):
        self.install()
        backup = admin.ADMIN / admin.deploy("update", self.owner)
        self.assertEqual((backup / "MaruNodeProbe").read_bytes(), b"original")
        self.assertEqual(admin.BINARY.read_bytes(), b"replacement")
        self.assertEqual(self.epoch.read_bytes(), self.initial)
        self.mutations.clear()
        admin.deploy("reset-budget", self.owner)
        new_epoch = self.epoch.read_bytes()
        self.assertNotEqual(new_epoch, self.initial)
        self.assertEqual(self.mutations, [])
        admin.deploy("remove", self.owner)
        self.assertIsNone(self.job)
        self.assertFalse(admin.BINARY.exists() or admin.PLIST.exists())
        self.assertEqual(self.epoch.read_bytes(), new_epoch)
        self.assertEqual((self.state / "budget.json").read_bytes(), b"latched")
        self.assertEqual((self.state / "report.json").read_bytes(), b"last observation")

    def test_remote_pseudoterminal_cannot_act_for_logged_in_console_owner(self):
        tty = SimpleNamespace(isatty=lambda: True)
        session = SimpleNamespace(platform="darwin", stdin=tty, stdout=tty,
                                  flags=SimpleNamespace(isolated=True, no_site=True, dont_write_bytecode=True))
        console = SimpleNamespace(pw_name="operator", pw_gid=20)
        process = SimpleNamespace(getuid=lambda: 0, geteuid=lambda: 0, getppid=lambda: 42,
                                  stat=lambda _: SimpleNamespace(st_uid=501), getgrouplist=lambda *_: [20, 80])
        with patch.multiple(admin, os=process, sys=session, apple_terminal=lambda _: False,
                            pwd=SimpleNamespace(getpwuid=lambda _: console),
                            run=lambda *_: CompletedProcess([], 0, "1 501", "")):
            with self.assertRaisesRegex(ValueError, "터미널"):
                admin.local_operator()

    def test_interactive_or_privileged_account_is_rejected(self):
        account = SimpleNamespace(pw_uid=410, pw_gid=410, pw_shell="/bin/zsh", pw_dir="/var/empty", pw_name=admin.USER)
        group = SimpleNamespace(gr_gid=410, gr_mem=[], gr_name=admin.USER)
        with patch.multiple(admin.pwd, getpwnam=lambda _: account, getpwuid=lambda _: account), \
                patch.multiple(admin.grp, getgrnam=lambda _: group, getgrgid=lambda _: group), \
                patch.object(admin.os, "getgrouplist", return_value=[410, 80]):
            with self.assertRaises(ValueError):
                admin.account()
            account.pw_shell = "/usr/bin/false"
            with self.assertRaises(ValueError):
                admin.account()
