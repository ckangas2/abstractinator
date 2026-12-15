#!/usr/bin/env python3
"""Is the local bioRxiv/medRxiv store healthy? Read by deploy/uptime_probe.sh.

update_biorxiv_db.R writes biorxiv_local_db/_status.json after every run: when
it finished, and whether the last complete week holds a usual number of
preprints (see biorxiv_health() there). This says whether that file is fresh
and good. Exit 0 if so, 1 if not, with the reason on stdout.

Usage: biorxiv_status.py STATUS_JSON [--max-age-hours N]
"""
import datetime as dt
import json
import sys

# The update runs daily at 4:15am; 36 hours allows one late or slow run.
MAX_AGE_HOURS = 36


def check(path, now=None, max_age_hours=MAX_AGE_HOURS):
    """(ok, reason) for the status file at path."""
    try:
        with open(path, encoding="utf-8") as fh:
            st = json.load(fh)
    except (OSError, ValueError) as e:
        return False, f"cannot read {path}: {e.__class__.__name__}"
    if not isinstance(st, dict):
        return False, "status file is not a JSON object"
    try:
        finished = dt.datetime.strptime(st["finished_at"], "%Y-%m-%dT%H:%M:%SZ")
    except (KeyError, TypeError, ValueError):
        return False, "status file has no valid finished_at"
    finished = finished.replace(tzinfo=dt.timezone.utc)
    now = now or dt.datetime.now(dt.timezone.utc)
    age = (now - finished).total_seconds() / 3600
    if age > max_age_hours:
        return False, f"last update finished {age:.0f} hours ago"
    if st.get("ok") is not True:
        problems = st.get("problems")
        if isinstance(problems, str):
            problems = [problems]
        if not isinstance(problems, list) or not problems:
            problems = ["marked not ok"]
        return False, "; ".join(str(p) for p in problems)
    return True, (f"ok: {st.get('recent_week')} preprints in the week to "
                  f"{st.get('week_ending')}, usual {st.get('usual_week')}")


def main(argv):
    args = argv[1:]
    hours = MAX_AGE_HOURS
    if "--max-age-hours" in args:
        i = args.index("--max-age-hours")
        hours = float(args[i + 1])
        del args[i:i + 2]
    if len(args) != 1:
        print(__doc__.strip().splitlines()[-1])
        return 2
    ok, reason = check(args[0], max_age_hours=hours)
    print(reason)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
