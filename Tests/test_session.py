#!/usr/bin/env python3
"""Mock-only lifecycle tests; NEVER invokes real pmset, sudo or authorization.

Tests render a temporary copy of session.sh with explicit command/path substitutions.
The shipped template contains no environment overrides. Real macOS lockf tests
serialization. The ps mock uses only process-existence probes for test children.
"""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest


TEMPLATE = Path(__file__).resolve().parents[1] / "Resources" / "session.sh"
TOKEN = "12345678-1234-1234-1234-123456789abc"


class SessionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="lidstay-session-test-")
        self.root = Path(self.temp.name)
        self.state = self.root / "state"
        self.lock = self.root / "operation-lock"
        self.lease_dir = self.root / "lease-dir"
        self.lease_dir.mkdir(mode=0o700)
        self.lease = self.lease_dir / "lease"
        self.lease.write_text(str(int(time.time())))
        self.power = self.root / "power"
        self.power.write_text("0")
        self.control = self.root / "control.json"
        self.control.write_text("{}")
        self.log = self.root / "calls"
        self.log.write_text("")
        self.children = []
        mock_pmset = self.root / "pmset"
        mock_pmset.write_text("#!/usr/bin/env python3\n" + f'''
import json, pathlib, sys, os
root = pathlib.Path({str(self.root)!r})
control = json.loads((root / "control.json").read_text())
args = sys.argv[1:]
if args == ["-g"]:
    if control.get("read_fail"):
        print("unavailable")
        sys.exit(1)
    print("System-wide power settings:")
    print(" SleepDisabled " + (root / "power").read_text().strip())
    if control.get("duplicate"):
        print(" SleepDisabled 0")
elif len(args) == 2 and args[0] == "disablesleep" and args[1] in ("0", "1"):
    with (root / "calls").open("a") as out:
        out.write(args[1] + "\\n")
    if not control.get("fail_set" + args[1]):
        (root / "power").write_text(args[1])
    # A lying successful exit verifies the caller really reads the value back.
    sys.exit(0)
else:
    sys.exit(99)
''')
        mock_pmset.chmod(0o755)
        mock_ps = self.root / "ps"
        mock_ps.write_text("#!/usr/bin/env python3\n" + '''
import os, sys
args = sys.argv[1:]
try:
    pid = int(args[args.index("-p")+1])
    os.kill(pid, 0)
except (ValueError, ProcessLookupError, IndexError):
    sys.exit(1)
if "lstart=" in args:
    print("TEST " + str(pid))
elif "uid=" in args:
    print(os.getuid())
else:
    sys.exit(99)
''')
        mock_ps.chmod(0o755)
        source = TEMPLATE.read_text()
        self.assertIn("EXPECTED_ROOT_UID=0", source)
        self.assertIn("/usr/bin/pmset", source)
        source = source.replace("STATE='/Library/Application Support/local.ari.LidStay'", f"STATE='{self.state}'")
        source = source.replace("EXPECTED_ROOT_UID=0", f"EXPECTED_ROOT_UID={os.getuid()}")
        source = source.replace("/usr/bin/pmset", str(mock_pmset))
        source = source.replace("/bin/ps", str(mock_ps))
        source = source.replace("/bin/sleep 0.1", "/bin/sleep 0.02")
        source = source.replace("/bin/sleep 1;", "/bin/sleep 0.1;")
        self.script = self.root / "session.sh"
        self.script.write_text(source)
        self.script.chmod(0o755)

    def tearDown(self):
        for child in self.children:
            if child.poll() is None:
                child.kill()
            child.communicate(timeout=5)
        self.temp.cleanup()

    def launch(self, mode="start", parent=None, parent_start=None, token=TOKEN, lease=None):
        parent = os.getpid() if parent is None else parent
        args = ["/usr/bin/lockf", "-k", "-t", "0", str(self.lock), "/bin/sh", str(self.script), mode,
                str(parent), parent_start or f"TEST {parent}", str(lease or self.lease), token]
        child = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.children.append(child)
        return child

    def run_mode(self, **kwargs):
        child = self.launch(**kwargs)
        output = child.communicate(timeout=12)
        return child.returncode, output

    def wait_status(self, desired):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            file = self.state / "status"
            if file.exists() and file.read_text().strip() == desired:
                return
            time.sleep(0.03)
        self.fail(f"Did not reach status {desired}; log={self.log.read_text()}")

    def stop(self, child):
        self.lease.write_text("stop")
        output = child.communicate(timeout=12)
        return child.returncode, output

    def config(self, **settings):
        temp = self.root / "control.new"
        temp.write_text(json.dumps(settings))
        temp.replace(self.control)

    def saved_state(self, original="0", pid="99999999", start="TEST 99999999", status="on"):
        self.state.mkdir(mode=0o755)
        fields = {"original": original, "token": TOKEN, "worker_pid": pid, "worker_start": start, "status": status}
        for name, value in fields.items():
            (self.state / name).write_text(value + "\n")
            (self.state / name).chmod(0o644)

    def test_start_stop_restores_zero(self):
        child = self.launch()
        self.wait_status("on")
        self.assertEqual(self.power.read_text(), "1")
        self.assertEqual((self.state / "original").read_text().strip(), "0")
        self.assertEqual(self.stop(child)[0], 0)
        self.assertEqual(self.power.read_text(), "0")
        self.assertFalse(self.state.exists())
        self.assertEqual(self.log.read_text().splitlines(), ["1", "0"])

    def test_preserves_preexisting_one(self):
        self.power.write_text("1")
        child = self.launch()
        self.wait_status("on")
        self.assertEqual(self.stop(child)[0], 0)
        self.assertEqual(self.power.read_text(), "1")
        self.assertEqual(self.log.read_text().splitlines(), ["1", "1"])

    def test_stop_before_authorization_never_enables(self):
        self.lease.write_text("stop")
        self.assertEqual(self.run_mode()[0], 7)
        self.assertEqual(self.log.read_text(), "")
        self.assertFalse(self.state.exists())

    def test_stale_future_invalid_leases_rejected(self):
        for value in [str(int(time.time())-30), str(int(time.time())+100), "", "12; touch /tmp/nope", "9"*40]:
            with self.subTest(value=value):
                self.lease.write_text(value)
                self.assertEqual(self.run_mode()[0], 7)
                self.assertEqual(self.log.read_text(), "")

    def test_pid_identity_mismatch_rejected(self):
        self.assertEqual(self.run_mode(parent_start="OLD IDENTITY")[0], 7)
        self.assertEqual(self.log.read_text(), "")

    def test_symlink_lease_rejected(self):
        alternate = self.lease_dir / "linked"
        alternate.symlink_to(self.lease)
        self.assertEqual(self.run_mode(lease=alternate)[0], 7)
        self.assertEqual(self.log.read_text(), "")

    def test_argument_injection_rejected(self):
        self.assertEqual(self.run_mode(token="1;echo bad")[0], 2)
        self.assertEqual(self.log.read_text(), "")

    def test_parent_exit_restores(self):
        parent = subprocess.Popen(["/bin/sleep", "60"])
        self.children.append(parent)
        child = self.launch(parent=parent.pid)
        self.wait_status("on")
        parent.terminate()
        parent.wait(timeout=5)
        child.communicate(timeout=12)
        self.assertEqual(child.returncode, 0)
        self.assertEqual(self.power.read_text(), "0")
        self.assertFalse(self.state.exists())

    def test_lost_lease_restores(self):
        child = self.launch()
        self.wait_status("on")
        self.lease.unlink()
        child.communicate(timeout=12)
        self.assertEqual(child.returncode, 0)
        self.assertEqual(self.power.read_text(), "0")

    def test_term_restores(self):
        child = self.launch()
        self.wait_status("on")
        worker = int((self.state / "worker_pid").read_text())
        os.kill(worker, signal.SIGTERM)
        child.communicate(timeout=12)
        self.assertEqual(child.returncode, 143)
        self.assertEqual(self.power.read_text(), "0")
        self.assertFalse(self.state.exists())

    def test_enable_readback_failure_rolls_back(self):
        self.config(fail_set1=True)
        self.assertEqual(self.run_mode()[0], 6)
        self.assertEqual(self.power.read_text(), "0")
        self.assertFalse(self.state.exists())

    def test_restore_failure_retains_recoverable_state(self):
        child = self.launch()
        self.wait_status("on")
        self.config(fail_set0=True)
        self.assertEqual(self.stop(child)[0], 6)
        self.assertEqual((self.state / "status").read_text().strip(), "error")
        self.assertEqual((self.state / "original").read_text().strip(), "0")
        self.config()
        self.assertEqual(self.run_mode(mode="recover")[0], 0)
        self.assertEqual(self.power.read_text(), "0")
        self.assertFalse(self.state.exists())

    def test_kill_leaves_state_then_recover_succeeds(self):
        child = self.launch()
        self.wait_status("on")
        os.kill(int((self.state / "worker_pid").read_text()), signal.SIGKILL)
        child.communicate(timeout=8)
        self.assertEqual(self.power.read_text(), "1")
        self.assertTrue(self.state.exists())
        self.assertEqual(self.run_mode(mode="recover")[0], 0)
        self.assertEqual(self.power.read_text(), "0")
        self.assertFalse(self.state.exists())

    def test_concurrent_recover_cannot_touch_active_session(self):
        child = self.launch()
        self.wait_status("on")
        self.assertNotEqual(self.run_mode(mode="recover")[0], 0)
        self.assertEqual(self.power.read_text(), "1")
        self.assertEqual(self.log.read_text().splitlines(), ["1"])
        self.assertEqual(self.stop(child)[0], 0)

    def test_concurrent_start_cannot_touch_active_session(self):
        child = self.launch()
        self.wait_status("on")
        self.assertNotEqual(self.run_mode()[0], 0)
        self.assertEqual(self.log.read_text().splitlines(), ["1"])
        self.assertEqual(self.stop(child)[0], 0)

    def test_recover_alive_record_refused(self):
        self.saved_state(pid=str(os.getpid()), start=f"TEST {os.getpid()}")
        self.assertEqual(self.run_mode(mode="recover")[0], 4)
        self.assertEqual(self.log.read_text(), "")

    def test_recover_pid_reuse_restores(self):
        self.saved_state(pid=str(os.getpid()), start="OLD START")
        self.power.write_text("1")
        self.assertEqual(self.run_mode(mode="recover")[0], 0)
        self.assertEqual(self.power.read_text(), "0")

    def test_recover_absent_is_noop(self):
        self.assertEqual(self.run_mode(mode="recover")[0], 0)
        self.assertEqual(self.log.read_text(), "")

    def test_recover_empty_initial_directory_is_safe(self):
        self.state.mkdir(mode=0o755)
        self.assertEqual(self.run_mode(mode="recover")[0], 0)
        self.assertEqual(self.log.read_text(), "")
        self.assertFalse(self.state.exists())

    def test_recover_rejects_symlink_and_unknown_files(self):
        self.saved_state()
        (self.state / "original").unlink()
        (self.state / "original").symlink_to(self.power)
        self.assertEqual(self.run_mode(mode="recover")[0], 5)
        self.assertEqual(self.log.read_text(), "")
        (self.state / "original").unlink()
        (self.state / "original").write_text("0\n")
        (self.state / "unexpected").write_text("keep me")
        self.assertEqual(self.run_mode(mode="recover")[0], 5)
        self.assertTrue((self.state / "unexpected").exists())

    def test_duplicate_power_output_fails_closed(self):
        self.config(duplicate=True)
        self.assertEqual(self.run_mode()[0], 6)
        self.assertEqual(self.log.read_text(), "")

    def test_existing_record_is_never_overwritten(self):
        self.saved_state()
        self.assertEqual(self.run_mode()[0], 4)
        self.assertEqual((self.state / "token").read_text().strip(), TOKEN)
        self.assertEqual(self.log.read_text(), "")


if __name__ == "__main__":
    unittest.main(verbosity=2)
