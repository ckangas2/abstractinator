"""deploy/uptime_probe.sh: the weekly snapshot and evidence checks.

Found in the bug hunt of 2026-12-12: the probe looked for the databases under
the checkout unless ABSTRACTINATOR_DATA_DIR was set, the systemd unit never set
it, and a database that wasn't there was skipped without a word, so the
"stale snapshot" alert could not fire. These run the real script with a
stand-in curl (no network) and a fake HOME.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
PROBE = os.path.join(REPO, "deploy", "uptime_probe.sh")


@unittest.skipUnless(shutil.which("bash"), "needs bash")
class WeeklyChecks(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="probe-test-")
        self.addCleanup(shutil.rmtree, self.dir, True)
        bin_dir = os.path.join(self.dir, "bin")
        os.makedirs(bin_dir)
        with open(os.path.join(bin_dir, "curl"), "w") as fh:
            fh.write("#!/bin/sh\nexit 7\n")         # every web probe fails fast
        os.chmod(os.path.join(bin_dir, "curl"), 0o755)
        self.env = {"PATH": bin_dir + ":/usr/bin:/bin", "HOME": self.dir,
                    "ABSTRACTINATOR_LIVE_DIR": REPO}
        self.csv = os.path.join(self.dir, "uptime.csv")

    def run_probe(self, **env):
        e = dict(self.env, **env)
        subprocess.run(["bash", PROBE, self.csv], env=e, check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
        with open(self.csv, encoding="utf-8") as fh:
            return {row[2]: row[3] for row in (line.split(",") for line in fh.read().splitlines()[1:])}

    def test_a_missing_database_is_a_failure_not_a_skip(self):
        rows = self.run_probe(ABSTRACTINATOR_DATA_DIR=os.path.join(self.dir, "nowhere"))
        self.assertEqual(rows.get("snapshot"), "404")
        self.assertEqual(rows.get("evidence"), "404")

    def test_a_database_that_is_there_is_checked(self):
        data = os.path.join(self.dir, "data")
        os.makedirs(os.path.join(data, "trial_snapshots"))
        open(os.path.join(data, "trial_snapshots", "trials.sqlite"), "w").close()
        rows = self.run_probe(ABSTRACTINATOR_DATA_DIR=data)
        # An empty file is not a complete, fresh snapshot: checked and failed.
        self.assertEqual(rows.get("snapshot"), "500")

    def test_unset_means_var_lib_like_everything_else(self):
        with open(PROBE, encoding="utf-8") as fh:
            self.assertIn('DATA="${ABSTRACTINATOR_DATA_DIR:-/var/lib/abstractinator}"', fh.read())


if __name__ == "__main__":
    unittest.main()
