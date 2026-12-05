#!/usr/bin/env python3
"""Reads `stall-stacks.log` (written by the app's `StallStacks`, on with `-SongbirdDebugStallStacks` or the switch in
Settings › Test tuning) and prints what the main thread was doing during its stalls: a call tree, the outermost
caller first, with how many milliseconds of the stalls passed under each call.

Usage: stall-stacks.py <stall-stacks.log> [options]

  --event TEXT     only stalls whose event contains TEXT ("song changed", "player opened", …)
  --step TEXT      only stalls whose debug-tour step contains TEXT ("skip", "open", …)
  --screen TEXT    only stalls on a screen whose name contains TEXT
  --min MS         only stalls at least this long (default 50)
  --run N          only the Nth run in the file, counting back from the newest (1 = newest; default all)
  --each           one tree per stall instead of one for all of them together
  --top N          instead of a tree: the N calls with the most time under them, the app's own first, then all;
                   a call counts once per stack, however often it recurs in it
  --least PERCENT  hide branches under this share of the tree (default 3)
  --symbols DIR    the phone's system symbols, to name the system's own functions on a file from the phone:
                   ~/Library/Developer/Xcode/iOS DeviceSupport/<phone and iOS>/arm64e/Symbols
                   (a simulator's file needs none: the names the app wrote down are already the right ones)
  --app DIR        a folder holding the build's .app or .dSYM, searched for the app's own images by name

The watcher copies the main thread's stack every 4 ms from 12 ms into a turn, so a stall's first 12 ms are not in
the tree, and a call shown with 8 ms was seen twice. A wait shows as the system call the thread sat in
(`__psynch_mutexwait`, `mach_msg2_trap`, `semaphore_wait_trap`), under whoever asked for it.

Where to get the file:
  simulator: "$(xcrun simctl get_app_container <simulator> me.joshpatra.songbird data)/Library/Application Support/Songbird/Diagnostics/stall-stacks.log"
  phone:     xcrun devicectl device copy from --device <id> --domain-type appDataContainer \\
               --domain-identifier me.joshpatra.songbird \\
               --source "Library/Application Support/Songbird/Diagnostics" --destination <folder>
"""
import argparse
import os
import subprocess
import sys


class Run:
    def __init__(self, header):
        self.header = header
        self.images = {}  # name -> (base, identifier, path)
        self.places = {}  # address -> (image, offset in image, symbol, offset in symbol)
        self.stalls = []


class Stall:
    def __init__(self, fields):
        self.time, self.ms, self.screen, self.event, self.step = (fields + [""] * 5)[:5]
        self.ms = int(self.ms or 0)
        self.samples = []  # (ms into the turn, [addresses, the running function first])


def read(path):
    runs = []
    for raw in open(path, errors="replace"):
        parts = raw.rstrip("\n").split("\t")
        kind = parts[0]
        if kind == "RUN":
            runs.append(Run(parts[1:]))
            continue
        if not runs:
            runs.append(Run([]))
        run = runs[-1]
        if kind == "IMG" and len(parts) >= 5:
            run.images[parts[1]] = (int(parts[2], 16), parts[3], parts[4])
        elif kind == "A" and len(parts) >= 6:
            run.places[int(parts[1], 16)] = (parts[2], int(parts[3], 16), parts[4], int(parts[5] or 0))
        elif kind == "STALL":
            run.stalls.append(Stall(parts[1:6]))
        elif kind == "S" and run.stalls and len(parts) >= 3:
            run.stalls[-1].samples.append((float(parts[1]), [int(a, 16) for a in parts[2].split()]))
    return runs


def demangle(names):
    """Swift's and C++'s mangled names in plain words."""
    plain = {}
    for tool, prefixes in ((["xcrun", "swift-demangle", "--simplified"], ("$s", "_$s", "$S", "_$S", "_T")), (["xcrun", "c++filt"], ("_Z", "__Z"))):
        wanted = sorted({n for n in names if n.startswith(prefixes)})
        if not wanted:
            continue
        try:
            out = subprocess.run(tool, input="\n".join(wanted), capture_output=True, text=True, timeout=120).stdout
        except (OSError, subprocess.SubprocessError):
            continue
        plain.update({mangled: line for mangled, line in zip(wanted, out.split("\n")) if line})
    return plain


def find_image(name, path, symbols, app):
    """A file on this Mac holding the image's symbols: the path itself (a simulator's images are the Mac's own
    files), the phone's system symbols, or the app's build."""
    if os.path.isfile(path):
        return path
    if symbols:
        candidate = os.path.join(symbols, path.lstrip("/"))
        if os.path.isfile(candidate):
            return candidate
    if app:
        for folder, _, files in os.walk(app):
            if name in files and ("/DWARF" in folder or ".app" in folder or ".framework" in folder):
                return os.path.join(folder, name)
    return None


def better_names(run, used, symbols, app):
    """Names from `atos` for the addresses whose image has a file on this Mac."""
    by_image = {}
    for address in used:
        place = run.places.get(address)
        if place:
            by_image.setdefault(place[0], []).append(address)
    names = {}
    for image, addresses in by_image.items():
        base, _, path = run.images.get(image, (0, "", ""))
        source = find_image(image, path, symbols, app) if base else None
        if not source:
            continue
        for start in range(0, len(addresses), 400):
            chunk = addresses[start:start + 400]
            try:
                out = subprocess.run(
                    ["xcrun", "atos", "-o", source, "-l", hex(base)] + [hex(a) for a in chunk],
                    capture_output=True, text=True, timeout=300,
                ).stdout.split("\n")
            except (OSError, subprocess.SubprocessError):
                break
            for address, line in zip(chunk, out):
                # "name (in Image) (file:line)" or "name (in Image) + 12"; an unknown address comes back as itself.
                name = line.split(" (in ")[0].strip()
                if name and not name.startswith("0x"):
                    names[address] = name
    return names


def is_app(image, path):
    return "/Songbird.app/" in path or image.startswith("Songbird")


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("file")
    parser.add_argument("--event", default="")
    parser.add_argument("--step", default="")
    parser.add_argument("--screen", default="")
    parser.add_argument("--min", type=int, default=50)
    parser.add_argument("--run", type=int, default=0)
    parser.add_argument("--each", action="store_true")
    parser.add_argument("--top", type=int, default=0)
    parser.add_argument("--least", type=float, default=3)
    parser.add_argument("--symbols", default="")
    parser.add_argument("--app", default="")
    parser.add_argument("-h", "--help", action="store_true")
    args = parser.parse_args()
    if args.help:
        print(__doc__)
        return

    runs = read(args.file)
    if args.run:
        runs = runs[-args.run:][:1]
    chosen = []
    for run in runs:
        for stall in run.stalls:
            if stall.ms >= args.min and args.event in stall.event and args.step in stall.step and args.screen in stall.screen:
                chosen.append((run, stall))
    if not chosen:
        print(f"no stalls match, of {sum(len(r.stalls) for r in runs)} in {len(runs)} runs")
        return

    # Names, a run at a time: the same address is another function in another run.
    names = {}
    for run in {id(r): r for r, _ in chosen}.values():
        used = {a for r, s in chosen if r is run for _, frames in s.samples for a in frames}
        plain = demangle([run.places[a][2] for a in used if a in run.places])
        better = better_names(run, used, args.symbols, args.app)
        better = {a: demangle([n]).get(n, n) for a, n in better.items()} if better else {}
        for address in used:
            image, offset, symbol, _ = run.places.get(address, ("?", 0, "", 0))
            name = better.get(address) or plain.get(symbol) or symbol or f"{image} + {offset:#x}"
            path = run.images.get(image, (0, "", ""))[2]
            names[(id(run), address)] = (("* " if is_app(image, path) else "  ") + name, image)

    def tree_of(pairs):
        root = {"ms": 0.0, "kids": {}}
        for run, stall in pairs:
            last = 12.0
            for at, frames in stall.samples:
                # A sample stands for the time since the one before it.
                weight = max(0.5, min(at - last, 12.0))
                last = at
                node = root
                node["ms"] += weight
                for address in reversed(frames):
                    key = names.get((id(run), address), ("  ?", "?"))
                    node = node["kids"].setdefault(key, {"ms": 0.0, "kids": {}})
                    node["ms"] += weight
        return root

    def show(node, key, indent, total):
        kids = sorted(node["kids"].items(), key=lambda kv: -kv[1]["ms"])
        kids = [(k, v) for k, v in kids if v["ms"] >= total * args.least / 100]
        # A chain of single callers folds to its last call, unless it is the app's own.
        while len(kids) == 1 and not key[0].startswith("*") and kids[0][1]["ms"] >= node["ms"] * 0.9:
            key, node = kids[0]
            kids = sorted(node["kids"].items(), key=lambda kv: -kv[1]["ms"])
            kids = [(k, v) for k, v in kids if v["ms"] >= total * args.least / 100]
        name, image = key
        print(f"{'  ' * indent}{node['ms']:6.0f} {name[:150]}  ({image})")
        for k, v in kids:
            show(v, k, indent + 1, total)

    def report(pairs, title):
        tree = tree_of(pairs)
        print(title)
        if tree["ms"] <= 0:
            print("  no stacks were copied for these (the watcher was off, or each ended within 12 ms of being watched)")
            return
        for k, v in sorted(tree["kids"].items(), key=lambda kv: -kv[1]["ms"]):
            if v["ms"] >= tree["ms"] * args.least / 100:
                show(v, k, 1, tree["ms"])

    if args.top:
        under = {}
        seen_ms = 0.0
        for run, stall in chosen:
            last = 12.0
            for at, frames in stall.samples:
                weight = max(0.5, min(at - last, 12.0))
                last = at
                seen_ms += weight
                for key in {names.get((id(run), a), ("  ?", "?")) for a in frames}:
                    under[key] = under.get(key, 0.0) + weight
        total = sum(s.ms for _, s in chosen)
        print(f"{len(chosen)} stalls, {total} ms in all, {seen_ms:.0f} ms of it seen in stacks")
        ranked = sorted(under.items(), key=lambda kv: -kv[1])
        for title, rows in (("the app's own", [r for r in ranked if r[0][0].startswith("*")]), ("all", ranked)):
            print(f"\n{title}")
            for (name, image), ms in rows[:args.top]:
                print(f"  {ms:6.0f}  {100 * ms / max(seen_ms, 1):4.0f}%  {name[2:150]}  ({image})")
        return

    if args.each:
        for run, stall in chosen:
            report([(run, stall)], f"\n{stall.time}  {stall.ms} ms  {stall.screen}  {stall.event}  {stall.step}  ({len(stall.samples)} stacks)")
    else:
        total = sum(s.ms for _, s in chosen)
        report(chosen, f"{len(chosen)} stalls, {total} ms in all (ms seen under each call; * = the app's own code)")


if __name__ == "__main__":
    main()
