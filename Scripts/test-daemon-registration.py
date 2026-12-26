#!/usr/bin/env python3
"""Exercise how Packaging/DEBIAN/postinst replaces the daemon, against a mock of `icli svc`."""
import json, os, subprocess, tempfile, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LABEL = "wiki.qaq.apelind"
HOOKS = ROOT / "Packaging/DEBIAN"
# Exclude only the setup of mobile's real home directory.
POSTINST = (HOOKS / "postinst").read_text()
POSTINST = POSTINST[POSTINST.index('app="@PREFIX@/Applications/'):]

# `domains` holds where the job is loaded; `old` whether that is still the
# instance from before. Like icli, `remove` clears one domain a call, and
# `bootout` fails while any domain has the job.
MOCK = r"""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
p = Path(os.environ["MOCK_STATE"]); s = json.loads(p.read_text()); args = sys.argv[1:]
s["calls"].append(args); verb, target, code = args[1], args[-1], 0
if args[:2] == ["app", "register"]:
    if not Path(target).is_dir(): code = 1
elif args[0] != "svc": code = 1
elif verb == "remove":
    if target == s["label"] and s["domains"] and s["mode"] != "stuck": s["domains"].pop(0)
elif not Path(target).is_file():
    print("message: path not found: " + target); code = 1
elif verb == "bootout":
    s["bootouts"] += 1
    if s["domains"] or (s["mode"] == "slow-exit" and s["bootouts"] < 3):
        print("message: 1 service(s) did not reach the requested state"); code = 1
elif verb == "load":
    s["loads"] += 1
    if s["mode"] == "refused": print("message: launchd rejected 1 path(s): 147"); code = 1
    else: s["domains"], s["old"] = ["system"], False
p.write_text(json.dumps(s)); sys.exit(code)
"""


class DaemonRegistrationTests(unittest.TestCase):
    def run_lifecycle(self, mode="normal", domains=(), hook="postinst", action="configure"):
        with tempfile.TemporaryDirectory(prefix="apelin-icli-test-") as tmp:
            base = Path(tmp)
            state, exe, daemons = base / "state.json", base / "Applications/Apelin.app/Vendor/bin/icli", base / "Library/LaunchDaemons"
            daemons.mkdir(parents=True); (daemons / f"{LABEL}.plist").write_text("<plist/>")
            state.write_text(json.dumps({"mode": mode, "label": LABEL, "domains": list(domains), "old": bool(domains),
                                         "bootouts": 0, "loads": 0, "calls": []}))
            if mode != "no-tool":
                exe.parent.mkdir(parents=True)
                exe.write_text(MOCK); exe.chmod(0o755)
            body = POSTINST if hook == "postinst" else (HOOKS / hook).read_text()
            if hook == "postrm":
                # Never fall back to a real system executable in a test.
                body = body.replace('"/usr/bin/$1" "/bin/$1"', '')
            script = "sleep() { :; }\n" + body.replace("@PREFIX@", str(base))
            res = subprocess.run(["/bin/sh", "-c", script, hook, action], cwd="/", env={**os.environ, "MOCK_STATE": str(state)},
                                 capture_output=True, text=True)
            return res, json.loads(state.read_text())

    def assert_loaded(self, res, st):
        self.assertEqual(res.returncode, 0, res.stderr); self.assertEqual(res.stderr, "")
        self.assertEqual(st["domains"], ["system"]); self.assertFalse(st["old"])

    def assert_fails(self, res, reason):
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("could not be registered", res.stderr); self.assertIn(reason, res.stderr)

    def test_first_install_loads_once(self):
        res, st = self.run_lifecycle()
        self.assert_loaded(res, st); self.assertEqual(st["loads"], 1)
        self.assertEqual(st["calls"][0][:2], ["app", "register"])
        self.assertEqual(st["calls"][-1], ["svc", "load", "--human", "--enable", f"{LABEL}.plist"])

    def test_prerm_clears_both_domains_before_removal(self):
        for action in ("remove", "deconfigure"):
            res, st = self.run_lifecycle(domains=["system", "user"], hook="prerm", action=action)
            self.assertEqual(res.returncode, 0); self.assertEqual(st["domains"], [])
            self.assertEqual(st["bootouts"], 1); self.assertEqual(st["loads"], 0)

    def test_removal_hooks_leave_upgrades_to_postinst(self):
        for hook in ("prerm", "postrm"):
            res, st = self.run_lifecycle(domains=["system"], hook=hook, action="upgrade")
            self.assertEqual(res.returncode, 0); self.assertEqual(st["calls"], [])

    def test_postrm_handles_absent_bundle_and_retries_when_available(self):
        for mode in ("no-tool", "normal"):
            res, st = self.run_lifecycle(mode, ["system", "user"], "postrm", "purge")
            self.assertEqual(res.returncode, 0)
            self.assertEqual(st["calls"], [] if mode == "no-tool" else [["svc", "remove", LABEL]] * 2)

    def test_an_old_job_is_replaced_in_whichever_domains_it_is(self):
        for domains in (["system"], ["user"], ["user", "system"]):
            with self.subTest(domains=domains):
                res, st = self.run_lifecycle(domains=domains)
                self.assert_loaded(res, st); self.assertEqual(st["loads"], 1)

    def test_an_old_process_that_is_slow_to_exit_is_waited_for(self):
        res, st = self.run_lifecycle("slow-exit", ["system"])
        self.assert_loaded(res, st); self.assertEqual((st["bootouts"], st["loads"]), (3, 1))

    def test_an_old_job_never_counts_as_the_new_install(self):
        res, st = self.run_lifecycle("stuck", ["system"])
        self.assert_fails(res, "did not reach the requested state"); self.assertEqual(st["loads"], 0)

    def test_a_refused_load_fails_with_the_reason(self):
        res, st = self.run_lifecycle("refused")
        self.assert_fails(res, "147"); self.assertEqual(st["loads"], 3)

    def test_a_missing_icli_fails_configuration(self):
        res, st = self.run_lifecycle("no-tool")
        self.assert_fails(res, "bundled icli is missing"); self.assertEqual(st["calls"], [])

    def test_the_plist_is_named_relative_to_its_directory(self):
        # icli does not see the paths roothide shows the script's shell.
        _, st = self.run_lifecycle()
        self.assertFalse([call for call in st["calls"] if call[0] == "svc" and any(arg.startswith("/") for arg in call)])


if __name__ == "__main__":
    unittest.main()
