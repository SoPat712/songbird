#!/usr/bin/env python3
"""Reads the hitch probe's lines out of an app log and prints, for each kind of step, how long the main thread was
busy in one go: the median and the worst of the step's "longest turn". Appends the medians to a history file and
shows each step's previous median beside it.

Usage: stall-report.py <app.log> <history.tsv> <commit> <tour label>

The probe (`-SongbirdDebugHitches`) prints, per step of a debug tour:
  BUSY step open: longest turn 41 ms, 3 turns over 8 ms
  HITCH step open: 2 hitches, 31 ms late over 1.4 s
Steps that repeat ("skip #2", "cover to lyrics #3") are counted as one kind. In the simulator the longest turn is
the number to read: its frame pacing follows the Mac's load, so the "ms late" there say little. A turn over
16 ms is a dropped frame at 60 a second, over 8 ms at 120; on the phone the same work takes about half as long.
"""
import datetime
import os
import re
import statistics
import sys

BUSY = re.compile(r"BUSY step (.+?): longest turn (\d+) ms")


def kind(step):
    step = re.sub(r"\s*#\d+$", "", step).strip()
    # The lyrics mark every line that becomes current; they are one kind of step.
    return "lyric line change" if re.fullmatch(r"line \d+", step) else step


def main():
    log, history, commit, label = sys.argv[1:5]
    turns = {}
    order = []
    with open(log, errors="replace") as handle:
        for line in handle:
            match = BUSY.search(line)
            if not match:
                continue
            name = kind(match.group(1))
            if name in ("launch", "done") or name.endswith("done"):
                continue
            if name not in turns:
                turns[name] = []
                order.append(name)
            turns[name].append(int(match.group(2)))
    if not turns:
        print(f"  {label}: no steps in the log (did the tour run? it needs a song to play)")
        return 1
    before = {}
    if os.path.exists(history):
        with open(history) as handle:
            for line in handle:
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 6:
                    before[(parts[2], parts[3])] = (parts[0], parts[1], float(parts[4]))
    stamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
    rows = []
    for name in order:
        values = turns[name]
        median = statistics.median(values)
        last = before.get((label, name))
        was = f"   was {last[2]:.0f} on {last[1]} ({last[0]})" if last else ""
        print(f"  {label:12s} {name:28s} median {median:5.0f} ms  worst {max(values):4d} ms  over {len(values):2d} steps{was}")
        rows.append((name, median, max(values), len(values)))
    with open(history, "a") as handle:
        for name, median, worst, count in rows:
            handle.write(f"{stamp}\t{commit}\t{label}\t{name}\t{median:.1f}\t{worst}\t{count}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
