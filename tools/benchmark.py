#!/usr/bin/env python3
"""Summarize one PhoneDive benchmark run without copying log text into the report."""
import argparse
import json
import math
import re
import statistics
import sys
from collections import defaultdict

EVENT = re.compile(
    r"\bPD_METRIC (test_tap_ms|dispatch_ms|channel_ms|first_frame_ms|scroll_wait_ms)"
    r"=(\d{1,9})(?: ok=([01]))?\s*$"
)


def summarize(lines):
    samples = defaultdict(list)
    failures = defaultdict(int)
    for line in lines:
        match = EVENT.search(line)
        if not match:
            continue
        metric, value, ok = match.groups()
        if metric in ("test_tap_ms", "dispatch_ms") and ok is None:
            continue
        values = samples[metric]
        if ok == "0":
            failures[metric] += 1
        else:
            values.append(int(value))
    result = {}
    for metric, values in sorted(samples.items()):
        values.sort()
        result[metric] = {
            "samples": len(values) + failures[metric],
            "failed": failures[metric],
            "median_ms": statistics.median(values) if values else None,
            "p95_ms": values[math.ceil(0.95 * len(values)) - 1] if values else None,
        }
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", nargs="?", type=argparse.FileType("r", errors="replace"), default=sys.stdin)
    args = parser.parse_args()
    report = summarize(args.log)
    if not report:
        parser.error("No recognized PhoneDive timing samples")
    print(json.dumps(report, indent=2))
