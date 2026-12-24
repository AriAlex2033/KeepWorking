#!/usr/bin/env python3
"""Audit observe_idle.py output. Does not infer idle time from wall-clock time."""
from datetime import datetime
from pathlib import Path
import argparse
import json


def summarize(log):
    samples = [row for row in log if "error" not in row]
    if not samples:
        raise ValueError("No samples")
    start, end = samples[0], samples[-1]
    times = [datetime.fromisoformat(x["time"]).timestamp() for x in samples]
    def policies(rows):
        return sorted({str(a["source"])+" "+str(a["sleepMin"])+"/"+str(a["screenMin"]) for a in rows})
    def valid_system(row):
        return len(row["system"]) == 1 and bool(row["system"][0])
    result = {
        "start": start["time"], "end": end["time"],
        "seconds": round(times[-1]-times[0],3),
        "largest_gap_seconds": round(max([b-a for a,b in zip(times,times[1:])] or [0]),3),
        "read_errors": len(log)-len(samples), "samples":len(samples),
        "mins_system_display": policies(samples),
        "own_system_request_samples":sum(map(valid_system,samples)),
        "distinct_system_request_ids": len({k for row in samples for k in row["system"] if k}),
        "own_screen_request_samples":sum(bool(r["screen"]) for r in samples),
        "others_system_min_max":[f(r["other_system"] for r in samples) for f in (min,max)],
        "disabled_yes":sum(r["disabled"]=="Yes" for r in samples),
        "max_observed_idle":max((r["idleSec"] for r in samples if r["idleSec"] is not None),default=None),
        "exceptions":[r["time"] for r in samples if not valid_system(r) or r["disabled"]!="Yes"][:12],
    }
    # Require an uninterrupted interval with a nonzero timer and the same
    # request. Cross-check both elapsed and idle clocks, including time gaps.
    windows = []
    left = None
    for i,r in enumerate(samples):
        key = (r["source"],r["sleepMin"],r["screenMin"],r["system"])
        idle = r["idleSec"]
        if not valid_system(r) or not r["sleepMin"] or idle is None or int(r["sleepMin"]) <= 0:
            left = None
            continue
        if left is None or times[i]-times[i-1] > 4 or times[i]<times[i-1] or key!=last_key or idle<last_idle:
            left = i
        timer = int(r["sleepMin"])*60
        if times[i]-times[left] >= timer and idle >= timer and r["disabled"] == "Yes":
            windows.append((r["sleepMin"],left,i))
        last_key, last_idle = key,idle
    result["observed_timer_crossings_min"] = sorted({w[0] for w in windows}) if len(log)==len(samples) else []
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", type=Path)
    args = parser.parse_args()
    print(json.dumps(summarize([json.loads(line) for line in args.file.read_text().splitlines() if line]), indent=2))
