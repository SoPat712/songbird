#!/usr/bin/env python3
"""Type-checks the whole app target with swiftc directly, against the modules the last simulator build left in
DerivedData-sim. No Xcode build and no project generation: every compile error of the app's own sources in four
to five minutes, where a guarded Xcode build on a busy Mac can take an hour. It does not link, sign or check
resources, so a real build still comes before anything is called built.

Needs one simulator build to have run (scripts/sim-tour.py or the xcodebuild line in it, logged to
~/.local/share/songbird/logs/sim-build.log): the app target's own swiftc flags are read from that log, and the
other modules (ServerKit, DesignSystem, the packages) are used as that build left them. After a change to a
module, build once more before trusting this.

Usage: scripts/app-typecheck.py [source root (default: this repo)] [jobs (default 2)]
The source root may be a scratch copy of the tree holding App/Sources, so edits can be checked before they go in.
It compiles like any build, so expect it to use several cores for a while.
"""
import os
import re
import shlex
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOG = os.path.expanduser("~/.local/share/songbird/logs/sim-build.log")
DROP_WITH_VALUE = {
    "-emit-module-path", "-output-file-map", "-emit-objc-header-path", "-index-store-path",
    "-emit-dependencies-path", "-emit-const-values-path", "-emit-localized-strings-path", "-const-gather-protocols-file",
    "-working-directory", "-j", "-clang-build-session-file", "-explicit-module-build-path", "-clang-scanner-module-cache-path",
    "-num-threads", "-index-unit-output-path", "-emit-reference-dependencies-path", "-emit-tbd-path", "-o",
    "-dependency-scan-serialize-diagnostics-path", "-dependency-scan-cache-path", "-scanner-prefix-map",
}
DROP = {
    "-emit-module", "-c", "-incremental", "-emit-objc-header", "-emit-dependencies", "-parseable-output",
    "-experimental-emit-module-separately", "-enable-batch-mode", "-emit-localized-strings", "-save-temps",
    "-disable-cmo", "-emit-const-values", "-explicit-module-build", "-use-frontend-parseable-output",
    "-no-color-diagnostics", "-whole-module-optimization", "-validate-clang-modules-once", "-serialize-diagnostics",
}


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else REPO
    jobs = sys.argv[2] if len(sys.argv) > 2 else "2"
    command = None
    with open(LOG, errors="replace") as handle:
        for line in handle:
            match = re.search(r"(\S*swiftc -module-name Songbird .*)", line)
            if match:
                command = match.group(1)
                break
    # A build that had nothing to compile for the app prints no command: the last one seen is kept beside the log.
    remembered = LOG + ".app-swiftc"
    if command is not None:
        with open(remembered, "w") as handle:
            handle.write(command)
    elif os.path.exists(remembered):
        with open(remembered) as handle:
            command = handle.read()
    if command is None:
        sys.exit("no swiftc command for the app target in " + LOG + " (build the simulator app once)")
    args = shlex.split(command)
    kept = []
    file_list = None
    skip = False
    for index, arg in enumerate(args):
        if skip:
            skip = False
            continue
        if arg in DROP_WITH_VALUE:
            skip = True
            continue
        if arg in DROP or arg.startswith("-emit-") or arg.endswith(".swift"):
            continue
        if arg.startswith("@") and arg.endswith(".SwiftFileList"):
            file_list = arg[1:]
            continue
        kept.append(arg)
    sources = []
    if file_list and os.path.exists(file_list):
        with open(file_list) as handle:
            for line in handle:
                path = line.strip().strip("'\"").replace("\\ ", " ")
                # Generated sources stay as built; the app's own are listed afresh below.
                if path and "/App/Sources/" not in path:
                    sources.append(path)
    for folder, _, files in os.walk(os.path.join(root, "App/Sources")):
        for name in files:
            if name.endswith(".swift"):
                sources.append(os.path.join(folder, name))
    listing = os.path.join(os.path.expanduser("~/.local/share/songbird/logs"), "app-typecheck.SwiftFileList")
    with open(listing, "w") as handle:
        handle.write("\n".join(sources) + "\n")
    run = [kept[0], "-typecheck", "-j", jobs] + kept[1:] + ["@" + listing]
    result = subprocess.run(run, cwd=REPO, capture_output=True, text=True)
    seen = set()
    errors = 0
    lines = (result.stderr + result.stdout).splitlines()
    for index, line in enumerate(lines):
        if " error: " in line and not line.lstrip().startswith("|"):
            short = line.replace(root + "/", "").replace(REPO + "/", "")
            if short not in seen:
                seen.add(short)
                errors += 1
                print(short[:300])
    print(f"app-typecheck: {len(sources)} files, {errors} errors, swiftc exit {result.returncode}")
    if result.returncode != 0 and errors == 0:
        print("\n".join(lines[-15:]))


if __name__ == "__main__":
    main()
