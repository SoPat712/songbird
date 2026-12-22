#!/usr/bin/env python3
"""Checks that every binary in a built Songbird.app states the "required reason" APIs it uses.

Apple reads one PrivacyInfo.xcprivacy per app, extension and framework at upload, and warns about or refuses a build
whose binary calls one of these APIs without a reason in its own manifest.

    scripts/check-privacy-manifests.py path/to/Songbird.app
"""

import plistlib
import subprocess
import sys
from pathlib import Path

# What Apple looks for: imported symbols, and selectors, which appear as plain strings in the binary.
APIS = {
    "UserDefaults": (["_OBJC_CLASS_$_NSUserDefaults"], []),
    "FileTimestamp": (
        [
            "_NSFileCreationDate", "_NSFileModificationDate", "_NSURLContentModificationDateKey",
            "_NSURLCreationDateKey", "_getattrlist", "_getattrlistbulk", "_fgetattrlist", "_stat", "_fstat",
            "_fstatat", "_lstat",
        ],
        ["fileModificationDate", "creationDate"],
    ),
    "SystemBootTime": (["_mach_absolute_time"], ["systemUptime"]),
    "DiskSpace": (
        [
            "_NSURLVolumeAvailableCapacityKey", "_NSURLVolumeAvailableCapacityForImportantUsageKey",
            "_NSURLVolumeAvailableCapacityForOpportunisticUsageKey", "_NSURLVolumeTotalCapacityKey",
            "_NSFileSystemFreeSize", "_NSFileSystemSize", "_statfs", "_statvfs", "_fstatfs", "_fstatvfs",
        ],
        [],
    ),
    "ActiveKeyboards": ([], ["activeInputModes"]),
}


def output(*command):
    return subprocess.run(command, capture_output=True, text=True, errors="replace", check=False).stdout


def used(binary):
    imported = set(output("xcrun", "nm", "-u", str(binary)).split())
    selectors = set(output("strings", "-a", str(binary)).splitlines())
    return {
        name: sorted((imported & set(symbols)) | (selectors & set(names)))
        for name, (symbols, names) in APIS.items()
        if imported & set(symbols) or selectors & set(names)
    }


def stated(bundle):
    manifest = bundle / "PrivacyInfo.xcprivacy"
    if not manifest.exists():
        return None
    entries = plistlib.loads(manifest.read_bytes()).get("NSPrivacyAccessedAPITypes", [])
    return {entry["NSPrivacyAccessedAPIType"].removeprefix("NSPrivacyAccessedAPICategory") for entry in entries}


def main():
    if len(sys.argv) != 2 or not (app := Path(sys.argv[1])).is_dir():
        sys.exit(__doc__)
    bundles = [app, *(path for kind in ("appex", "framework", "app") for path in sorted(app.rglob(f"*.{kind}")))]
    missing = 0
    for bundle in bundles:
        binaries = [bundle / bundle.stem, *bundle.glob("*.debug.dylib")]
        found = {}
        for binary in filter(Path.is_file, binaries):
            for name, evidence in used(binary).items():
                found.setdefault(name, set()).update(evidence)
        states = stated(bundle)
        name = bundle.name if bundle == app else str(bundle.relative_to(app))
        for api in sorted(set(found) - (states or set())):
            missing += 1
            print(f"{name}: uses {api} ({', '.join(sorted(found[api]))}) and doesn't state it")
        if unused := sorted((states or set()) - set(found)):
            print(f"{name}: states {', '.join(unused)}, not found in its binary")
    print(f"{len(bundles)} bundles checked, {missing} missing")
    sys.exit(1 if missing else 0)


if __name__ == "__main__":
    main()
