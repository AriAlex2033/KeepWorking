#!/usr/bin/env python3
"""Read-only sleep audit for the running app. Never changes a timer or simulates input.
Records only inactivity duration, power flags, timer values, counts and our assertion IDs.
"""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
import time


def read(*args):
    env = dict(os.environ, LC_ALL="C")
    return subprocess.check_output(args, env=env, timeout=5).decode("utf-8", "replace")


def get_value(source, regex):
    match = re.search(regex, source, re.M)
    return match.group(1) if match else None


def sample():
    root = read("/usr/sbin/ioreg", "-r", "-c", "IOPMrootDomain", "-l", "-d", "1")
    hid = read("/usr/sbin/ioreg", "-r", "-c", "IOHIDSystem", "-l", "-d", "1")
    idle = get_value(hid, r'"HIDIdleTime" = (\d+)')
    pm = read("/usr/bin/pmset", "-g", "assertions")
    source = get_value(read("/usr/bin/pmset", "-g", "batt"), r"Now drawing from '(.*?)'")
    policy = read("/usr/bin/pmset", "-g", "custom")
    section = policy.split((source or "?") + ":", 1)[-1].split("\nAC Power:")[0] if source and source + ":" in policy else ""
    result = {
        "time": dt.datetime.now().astimezone().isoformat(timespec="milliseconds"),
        "monotonic": round(time.monotonic(), 3),
        "source": source,
        "sleepMin": get_value(section, r"^\s*sleep\s+(\d+)"),
        "screenMin": get_value(section, r"^\s*displaysleep\s+(\d+)"),
        "disabled": get_value(root, r'"SleepDisabled" = (Yes|No)'),
        "closed": get_value(root, r'"AppleClamshellState" = (Yes|No)'),
        "idleSec": round(int(idle)/1e9, 3) if idle else None,
    }
    for key, name in [("system", "PreventUserIdleSystemSleep"), ("screen", "PreventUserIdleDisplaySleep")]:
        holders = [s for s in pm.splitlines() if re.search(r"pid \d+\(", s) and " " + name + " " in s]
        owned = [s for s in holders if "(LidStay):" in s and "Keep Working" in s]
        result[key] = [get_value(s, r"\[(0x[0-9a-fA-F]+)\]") for s in owned]
        result["other_" + key] = len(holders) - len(owned)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=360)
    parser.add_argument("--interval", type=float, default=2)
    args = parser.parse_args()
    if not (0 <= args.seconds <= 3600 and 0.5 <= args.interval <= 30):
        parser.error("Use 0–3600 seconds with 0.5–30 seconds between samples")
    start = tick = time.monotonic()
    while True:
        try:
            print(json.dumps(sample(), ensure_ascii=False), flush=True)
        except (subprocess.SubprocessError, OSError) as err:
            print(json.dumps({"time":dt.datetime.now().isoformat(), "error": type(err).__name__}), flush=True)
        if time.monotonic() - start >= args.seconds:
            break
        tick = max(tick + args.interval, time.monotonic() + 0.05)
        time.sleep(max(0, tick - time.monotonic()))


if __name__ == "__main__":
    main()
