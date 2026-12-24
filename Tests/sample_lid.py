#!/usr/bin/env python3
"""Sample physical lid state once per second. Output is flushed JSON Lines.

Start with the lid open, close it for about 60 seconds, then reopen.
Example: python3 Tests/sample_lid.py > lid-samples.jsonl
Exit 0 means this process observed sustained execution across one lid cycle.
"""
import argparse
from datetime import datetime, timezone
import json
import re
import subprocess
import time


MIN_CLOSED_SECONDS = 50
MIN_CLOSED_SAMPLES = 40
MAX_GAP_SECONDS = 5


def lid_closed():
    run = subprocess.run(
        ["/usr/sbin/ioreg", "-r", "-c", "IOPMrootDomain", "-d", "1"],
        check=True, capture_output=True, timeout=3,
    )
    values = re.findall(rb'^\s*"AppleClamshellState"\s*=\s*(Yes|No)\s*$', run.stdout, re.M)
    if len(values) != 1:
        raise ValueError("expected one AppleClamshellState boolean")
    return values[0] == b"Yes"


def emit(**entry):
    print(json.dumps(entry, ensure_ascii=False), flush=True)


def sample(timeout):
    start = time.time()
    deadline = time.monotonic() + timeout
    previous = first_closed = last_closed = None
    closed_samples = 0
    largest_gap = 0.0
    seq = 0
    observed_reopen = False
    reason = "deadline reached before a complete lid cycle"
    while time.monotonic() < deadline and time.time() - start < timeout:
        try:
            closed = lid_closed()
        except (OSError, subprocess.SubprocessError, ValueError) as error:
            reason = f"cannot read lid state: {error}"
            break
        now = time.time()
        seq += 1
        gap = None if previous is None else now - previous
        emit(seq=seq, utc=datetime.fromtimestamp(now, timezone.utc).isoformat(),
             lid="closed" if closed else "open", gap_seconds=gap)
        if previous is None and closed:
            reason = "first sample must be open"
            break
        if gap is not None and gap <= 0:
            reason = "wall clock did not advance"
            break
        if closed or first_closed is not None:
            largest_gap = max(largest_gap, gap)
        if closed:
            if first_closed is None:
                first_closed = now
            last_closed = now
            closed_samples += 1
        elif first_closed is not None:
            observed_reopen = True
            reason = "lid reopened"
            break
        previous = now
        time.sleep(1)
    closed_span = 0 if first_closed is None else last_closed - first_closed
    passed = (observed_reopen and closed_span >= MIN_CLOSED_SECONDS and
              closed_samples >= MIN_CLOSED_SAMPLES and largest_gap <= MAX_GAP_SECONDS)
    emit(result="pass" if passed else "inconclusive", stop=reason,
         closed_span_seconds=closed_span, closed_samples=closed_samples,
         max_transition_or_closed_gap_seconds=largest_gap,
         min_closed_seconds=MIN_CLOSED_SECONDS, min_closed_samples=MIN_CLOSED_SAMPLES,
         max_allowed_gap_seconds=MAX_GAP_SECONDS)
    return 0 if passed else 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--timeout", type=int, default=300, help="total seconds (default 300)")
    args = parser.parse_args()
    if args.timeout < 1:
        parser.error("--timeout must be positive")
    raise SystemExit(sample(args.timeout))
