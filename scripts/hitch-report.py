#!/usr/bin/env python3
"""Reads XCTest's "measured [...]" lines out of an xcodebuild log, prints them as a table with each test's
previous median from the history file beside it, and appends this run to the history.

Usage: hitch-report.py <xcodebuild.log> <history.tsv> <commit>

A line looks like:
  ...PhoneHitchTests.swift:41: Test Case '-[SongbirdUITests.PhoneHitchTests testSkips]' measured
  [Hitch Time Ratio (Songbird), ms/s] average: 7.120, relative standard deviation: 21.3%, values: [5.1, 7.0, 9.2], ...
"""
import datetime
import os
import re
import statistics
import sys

LINE = re.compile(r"Test Case '-\[\S+ (\w+)\]' measured \[([^\]]+)\] average: ([\d.eE+-]+).*?values: \[([^\]]*)\]")


def rating(metric, median):
    if not metric.startswith("Hitch Time Ratio"):
        return ""
    return "good" if median < 5 else "noticed" if median < 10 else "BAD"


def main():
    log, history, commit = sys.argv[1], sys.argv[2], sys.argv[3]
    rows = []
    with open(log, errors="replace") as handle:
        for line in handle:
            match = LINE.search(line)
            if not match:
                continue
            values = [float(v) for v in match.group(4).split(",") if v.strip()]
            if values:
                rows.append((match.group(1), match.group(2), statistics.median(values), values))
    if not rows:
        print("  no measurements in the log (the simulator reports none; on the phone, read the log's end)")
        return
    before = {}
    if os.path.exists(history):
        with open(history) as handle:
            for line in handle:
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 5:
                    before[(parts[2], parts[3])] = (parts[0], parts[1], float(parts[4]))
    stamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
    for test, metric, median, values in rows:
        last = before.get((test, metric))
        was = f"   was {last[2]:.2f} on {last[1]} ({last[0]})" if last else ""
        shown = ", ".join(f"{v:.2f}" for v in values)
        print(f"  {test:28s} {metric:44s} median {median:8.2f}  [{shown}] {rating(metric, median)}{was}")
    with open(history, "a") as handle:
        for test, metric, median, values in rows:
            shown = " ".join(f"{v:.3f}" for v in values)
            handle.write(f"{stamp}\t{commit}\t{test}\t{metric}\t{median:.3f}\t{shown}\n")


if __name__ == "__main__":
    main()
