"""deploy/biorxiv_status.py: the uptime probe's check on the bioRxiv store.

From 2026-10-03 the daily update "succeeded" while fetching a handful of
preprints a day, and nothing noticed for two months. update_biorxiv_db.R now
writes _status.json after every run; this checks the probe reads it right.
"""
import datetime as dt
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
SCRIPT = os.path.join(REPO, "deploy", "biorxiv_status.py")
PROBE = os.path.join(REPO, "deploy", "uptime_probe.sh")

spec = importlib.util.spec_from_file_location("biorxiv_status", SCRIPT)
bs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bs)

NOW = dt.datetime(2026, 12, 15, 12, 0, tzinfo=dt.timezone.utc)


class Check(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="bxs-test-")
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.path = os.path.join(self.dir, "_status.json")

    def write(self, **st):
        with open(self.path, "w", encoding="utf-8") as fh:
            json.dump(st, fh)

    def test_fresh_and_ok(self):
        self.write(finished_at="2026-12-15T10:16:00Z", ok=True, recent_week=9000,
                   usual_week=9500, week_ending="2026-12-11", problems=[])
        ok, why = bs.check(self.path, now=NOW)
        self.assertTrue(ok)
        self.assertIn("9000", why)

    def test_stale(self):
        self.write(finished_at="2026-12-13T10:16:00Z", ok=True, problems=[])
        ok, why = bs.check(self.path, now=NOW)
        self.assertFalse(ok)
        self.assertIn("hours ago", why)

    def test_short_store(self):
        self.write(finished_at="2026-12-15T10:16:00Z", ok=False,
                   problems=["35 preprints in the week to 2026-10-11, against a usual 700"])
        ok, why = bs.check(self.path, now=NOW)
        self.assertFalse(ok)
        self.assertIn("against a usual 700", why)

    def test_one_problem_as_a_string_still_reads(self):
        self.write(finished_at="2026-12-15T10:16:00Z", ok=False, problems="update failed: boom")
        self.assertEqual(bs.check(self.path, now=NOW), (False, "update failed: boom"))

    def test_missing_or_broken_file(self):
        self.assertFalse(bs.check(os.path.join(self.dir, "none.json"), now=NOW)[0])
        with open(self.path, "w") as fh:
            fh.write("{not json")
        self.assertFalse(bs.check(self.path, now=NOW)[0])
        self.write(ok=True)
        self.assertEqual(bs.check(self.path, now=NOW), (False, "status file has no valid finished_at"))

    def test_ok_must_be_true_not_truthy(self):
        self.write(finished_at="2026-12-15T10:16:00Z", ok="yes")
        self.assertFalse(bs.check(self.path, now=NOW)[0])


@unittest.skipUnless(shutil.which("bash"), "needs bash")
class InTheProbe(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="bxs-probe-")
        self.addCleanup(shutil.rmtree, self.dir, True)
        bin_dir = os.path.join(self.dir, "bin")
        os.makedirs(bin_dir)
        with open(os.path.join(bin_dir, "curl"), "w") as fh:
            fh.write("#!/bin/sh\nexit 7\n")
        os.chmod(os.path.join(bin_dir, "curl"), 0o755)
        self.csv = os.path.join(self.dir, "uptime.csv")
        self.status = os.path.join(self.dir, "_status.json")
        self.env = {"PATH": bin_dir + ":/usr/bin:/bin", "HOME": self.dir,
                    "ABSTRACTINATOR_LIVE_DIR": REPO,
                    "ABSTRACTINATOR_DATA_DIR": os.path.join(self.dir, "nowhere"),
                    "ABSTRACTINATOR_BIORXIV_STATUS": self.status}

    def row(self):
        subprocess.run(["bash", PROBE, self.csv], env=self.env, check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
        with open(self.csv, encoding="utf-8") as fh:
            rows = {r[2]: r[3] for r in (l.split(",") for l in fh.read().splitlines()[1:])}
        return rows.get("biorxiv")

    def test_missing_status_is_a_failure(self):
        self.assertEqual(self.row(), "404")

    def test_fresh_status_passes_and_bad_status_fails(self):
        now = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        with open(self.status, "w") as fh:
            json.dump({"finished_at": now, "ok": True, "problems": []}, fh)
        self.assertEqual(self.row(), "200")
        with open(self.status, "w") as fh:
            json.dump({"finished_at": now, "ok": False, "problems": ["short"]}, fh)
        self.assertEqual(self.row(), "500")


if __name__ == "__main__":
    unittest.main()
