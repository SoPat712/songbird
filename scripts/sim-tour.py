#!/usr/bin/env python3
"""Capture the simulator route tour: build the app, then launch it on every DEBUG route and screenshot each one."""

import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time
from datetime import datetime, timezone


ROOT = Path(__file__).resolve().parent.parent


def load_local_settings():
    """Machine-specific settings (simulator, test server, accounts file) from ~/.config/songbird/local.env, which
    stays outside the repo; the environment wins over the file. See CONTRIBUTING.md."""
    path = Path(os.path.expandvars(os.environ.get("SONGBIRD_LOCAL_ENV", "$HOME/.config/songbird/local.env")))
    if not path.is_file():
        return
    for line in path.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            os.environ.setdefault(key.strip(), os.path.expandvars(value.strip().strip('"')))


load_local_settings()
SIMULATOR = os.environ.get("SONGBIRD_SIMULATOR", "")
BUNDLE_ID = "me.joshpatra.songbird"
# SONGBIRD_SIM_DERIVED_DATA and SONGBIRD_SIM_BUILD_SETTINGS (e.g. "SWIFT_OPTIMIZATION_LEVEL=-O") build a variant,
# such as an optimized DEBUG app for profiling, without disturbing the usual incremental build.
DERIVED_DATA = Path(os.environ.get("SONGBIRD_SIM_DERIVED_DATA", Path.home() / ".local/share/songbird/DerivedData-sim"))
# KEY=value lines: JELLYFIN_URL, JELLYFIN_LISTENER_USER/PASSWORD, and optionally JELLYFIN_LISTENER2_* and
# JELLYFIN_ADMIN_* for a second listener and the server owner.
ACCOUNTS = Path(os.environ.get("SONGBIRD_TEST_ACCOUNTS", Path.home() / ".config/songbird/test-accounts.env"))
SCREENSHOT_ROOT = Path.home() / ".local/share/songbird/screenshots"
BUILD_LOG = Path.home() / ".local/share/songbird/logs/sim-tour-build.log"
READY_MARKER = Path("Library/Caches/songbird-route-ready")
CREDENTIAL_KEYS = {
    "JELLYFIN_URL": "SIMCTL_CHILD_SONGBIRD_UITEST_SERVER",
    "JELLYFIN_LISTENER_USER": "SIMCTL_CHILD_SONGBIRD_UITEST_USER",
    "JELLYFIN_LISTENER_PASSWORD": "SIMCTL_CHILD_SONGBIRD_UITEST_PASSWORD",
}
ONBOARDING_ROUTES = (
    "onboarding-welcome",
    "onboarding-allstarr",
    "onboarding-server",
    "onboarding-signin",
    "onboarding-quickconnect",
)
# Preview-data screens (DEBUG): no server or sign-in needed.
FIXTURE_ROUTES = (
    "fixture-lyrics",
    "fixture-lyrics-long",
    "fixture-artwork",
    "fixture-queue",
    "fixture-queue-skips",
    "fixture-queue-card",
    "fixture-queue-card:earlier",
    "fixture-duet",
    "fixture-karaoke-ui",
    "fixture-karaoke-nolyrics",
    "fixture-lyrics-plain",
    "fixture-held",
    "fixture-translate",
    "fixture-loading",
    "fixture-driving",
    "fixture-recently-played",
    "fixture-short-song:7",
    "fixture-covers:albums",
    "fixture-covers:jump",
    "fixture-lyrics-loading",
    "fixture-library-choice",
    "fixture-add-songs",
    "fixture-add-songs:loading",
    "fixture-add-songs:results",
    "fixture-add-songs:searching",
    "fixture-add-songs:nothing",
    "fixture-add-songs:error",
    "fixture-playlist-end",
    "fixture-playlist-end:marks",
    "fixture-playlist-end:empty",
    "fixture-add-to-playlist",
    "fixture-add-to-playlist:marked",
    "fixture-add-to-playlist:saving",
    "fixture-add-to-playlist:player",
    "fixture-genres",
    "fixture-genres:on",
    "fixture-genres:two",
    "fixture-genres:loading",
    "fixture-genres:playlist",
    "fixture-genres:playlist,on",
    "fixture-genres:playlist,loading",
    "fixture-genres:playlist,none",
    "fixture-equalizer",
    "fixture-downloads",
    "fixture-downloads:full",
    "fixture-scrobbling",
    "fixture-scrobbling:refused",
    "fixture-approve-device",
    "fixture-approve-device:code",
    "fixture-approve-device:wrong",
    "fixture-approve-device:off",
    "fixture-approve-device:refused",
    "fixture-approve-device:offline",
    "fixture-approve-device:done",
    "fixture-home",
    "fixture-for-you",
    "fixture-listening",
    "fixture-listening:error",
    "fixture-listening:rows",
    "fixture-made-for-you",
    "fixture-made-for-you:plain",
    "fixture-library",
    "fixture-library:playing",
    "fixture-library:offline",
    "fixture-library:loading",
    "fixture-library:long",
    "fixture-library:pins",
    "fixture-on-device",
    "fixture-on-device-many",
    "fixture-swipes",
    "fixture-beat-colors",
    "fixture-lyrics-activity",
    "fixture-lyrics-picture",
    "fixture-lyrics-picture:pale",
    "fixture-lyrics-picture:pale-duet",
    "fixture-lyrics-picture:long",
    "fixture-lyrics-picture:arabic",
    "fixture-lyrics-picture:translate",
    "fixture-lyrics-picture:none",
    "fixture-stage",
    "fixture-stage:full",
    "fixture-stage:queue",
    "fixture-stage:queue-earlier",
    "fixture-stage:none",
    "fixture-stage:none-cover",
    "fixture-stage:none-last-cover",
    "fixture-stage:karaoke",
    "fixture-stage:karaoke-under",
    "fixture-stage:karaoke-panel",
)
SIGNED_OUT_ROUTES = ONBOARDING_ROUTES + FIXTURE_ROUTES
ROUTES = SIGNED_OUT_ROUTES + (
    "home",
    "home-scrolled",
    "home-made-for-you",
    "home-jump-back-in",
    "home-recently-played",
    "library",
    "playlists",
    "playlist-first",
    "mix-first",
    "genre-first",
    "decade-first",
    "artists",
    "artist-first",
    "albums",
    "album-first",
    "songs",
    "on-device",
    "favorites",
    "search",
    "search-results:a",
    "search-results:charli",
    "search-results:bunny",
    "search-results:say now",
    "search-lyrics:love",
    "song-details-first",
    "play-first-album",
    "now-playing-lyrics",
    "now-playing-artwork",
    "now-playing-notes",
    "now-playing-queue",
    "wrong-lyrics",
    "wrong-song",
    "play-from",
    "report-problem",
    "sleep-timer",
    "you",
    "accounts",
    "settings-playback",
    "settings-playback:mini",
    "settings-playback:tuning",
    "settings-eq",
    "settings-swipes",
    "settings-server",
    "settings-downloads",
    "settings-storage",
    "settings-scrobbling",
    "for-you",
    "for-you-listening",
    "for-you-recap",
    "driving",
    "support",
    "play-on",
)
# The only routes a real account may visit, read-only (to measure with a real library and history, with nothing
# destructive on that account). Each only browses: nothing here plays a song (playback reports plays and scrobbles), hearts,
# edits a playlist, reports a problem or changes a setting.
OWNER_READ_ONLY_ROUTES = (
    "home", "home-scrolled", "for-you", "library", "playlists", "playlist-first", "artists", "artist-first",
    "albums", "album-first", "songs", "search", "search-results:a", "search-results:charli", "search-results:bunny",
    "search-lyrics:love", "song-details-first",
)
# Routes a `--keep-state` run may open. The saved account could be any earlier run's, a real one included, so only
# pages that change nothing by being shown.
KEEP_STATE_ROUTES = OWNER_READ_ONLY_ROUTES + ("you", "on-device", "favorites", "settings-storage", "settings-downloads", "play-on")
# SwiftUI context menus cannot be opened through the route interface.
SKIPPED_ROUTES = ("song-menu-first",)
# Routes that write something as the signed-in listener and undo it (`follow-probe` follows and unfollows one
# artist). Run only when named, never as part of the whole tour, and never on a real account.
PROBE_ROUTES = ("follow-probe",)
PASSES = (
    ("light", "light", "large"),
    ("dark", "dark", "large"),
    # Signs in as plain Jellyfin (allstarr detection off) to check every screen without allstarr.
    ("dark-plain", "dark", "large"),
    ("dark-accessibility-extra-large", "dark", "accessibility-extra-large"),
    # The largest sizes, where layouts break first: the biggest standard size and the biggest accessibility size.
    ("dark-extra-extra-extra-large", "dark", "extra-extra-extra-large"),
    ("dark-accessibility-extra-extra-extra-large", "dark", "accessibility-extra-extra-extra-large"),
    ("dark-landscape", "dark", "large"),
)


class TourInterrupted(Exception):
    pass


def interrupt(_signum, _frame):
    raise TourInterrupted()


def read_value(path, key):
    """Read one literal assignment without interpreting shell syntax."""
    prefix = key + "="
    with path.open(encoding="utf-8") as source:
        for line in source:
            line = line.rstrip("\n")
            if line.startswith(prefix):
                value = line[len(prefix):].strip()
                if (
                    len(value) >= 2
                    and value[0] == value[-1]
                    and value[0] in "\"'"
                ):
                    value = value[1:-1]
                return value
    return ""


def create_output():
    SCREENSHOT_ROOT.mkdir(parents=True, exist_ok=True)
    timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    for suffix in range(1000):
        name = timestamp if suffix == 0 else "{}-{}".format(timestamp, suffix)
        output = SCREENSHOT_ROOT / name
        try:
            output.mkdir()
            return output
        except FileExistsError:
            continue
    raise OSError("Cannot create screenshot output directory")


class Tour:
    def __init__(self, output, server=None, network_log=False, listener="1"):
        self.output = output
        self.listener = listener
        self.server = server
        self.network_log = network_log
        self.launch_args = []
        self.hold = 0
        # Navidrome's public demo server instead of the test account: no sign-in values are read or passed.
        self.subsonic_demo = False
        self.app_log = None
        self.app_log_dir = None
        self.network_log_full = False
        # Start from what the app saved in an earlier run instead of signing in fresh.
        self.keep_state = False
        self.failures = 0
        self.count = 0
        self.environment = os.environ.copy()
        # These values belong only to the process that launches the app.
        for key, target in CREDENTIAL_KEYS.items():
            self.environment.pop(key, None)
            self.environment.pop(target, None)
        self.launch_environment = None

    def fail(self, message):
        self.failures += 1
        print("ERROR: " + message, file=sys.stderr, flush=True)

    def command(self, args, label, timeout=30, capture=False, report=True, env=None, log=None):
        # Launch diagnostics can contain credentials. Never display subprocess
        # output or exception strings, even when a command fails or times out.
        # Only the build, which never sees the credentials, may write a log.
        try:
            result = subprocess.run(
                args,
                cwd=ROOT,
                env=self.environment if env is None else env,
                stdout=log if log is not None else (subprocess.PIPE if capture else subprocess.DEVNULL),
                stderr=subprocess.STDOUT if log is not None else subprocess.DEVNULL,
                text=True,
                timeout=timeout,
                check=False,
            )
        except subprocess.TimeoutExpired:
            if report:
                self.fail(label + " timed out.")
            return None
        except (OSError, UnicodeError):
            if report:
                self.fail(label + " could not run.")
            return None
        if result.returncode:
            if report:
                self.fail(label + " failed (exit {}).".format(result.returncode))
            return None
        return result

    def simctl(self, args, label, **kwargs):
        return self.command(["xcrun", "simctl"] + args, label, **kwargs)

    def load_credentials(self):
        launch_environment = self.environment.copy()
        try:
            for key, target in CREDENTIAL_KEYS.items():
                source = key
                if self.listener == "2":
                    source = key.replace("JELLYFIN_LISTENER_", "JELLYFIN_LISTENER2_")
                elif self.listener == "owner":
                    # A real account (JELLYFIN_ADMIN_*), read-only, to time a real library (OWNER_READ_ONLY_ROUTES).
                    source = key.replace("JELLYFIN_LISTENER_", "JELLYFIN_ADMIN_")
                value = self.server if key == "JELLYFIN_URL" and self.server else read_value(ACCOUNTS, source)
                if not value:
                    self.fail("Required account setting is missing: " + key)
                    return False
                launch_environment[target] = value
        except (OSError, UnicodeError):
            self.fail("Could not read the test account settings.")
            return False
        self.launch_environment = launch_environment
        return True

    def build_and_install(self):
        # Looking at more screens of the same build needs neither a compile nor the build slot of a shared Mac.
        if os.environ.get("SONGBIRD_SIM_REUSE_BUILD") == "1":
            print("Using the app already installed.", flush=True)
            return self.container() is not None
        print("Building Songbird Debug (log: " + str(BUILD_LOG) + ")...", flush=True)
        BUILD_LOG.parent.mkdir(parents=True, exist_ok=True)
        with BUILD_LOG.open("w", encoding="utf-8") as log:
            # Regenerate first so newly added source files are part of the project, as build-device.sh does.
            if self.command(
                ["mise", "exec", "--", "tuist", "generate", "--no-open"], "Project generation", timeout=300, log=log
            ) is None:
                return False
            result = self.command(
                [
                    "xcodebuild",
                    "-workspace", "Songbird.xcworkspace",
                    "-scheme", "Songbird",
                    "-configuration", "Debug",
                    "-destination", "platform=iOS Simulator,id=" + SIMULATOR,
                    "-derivedDataPath", str(DERIVED_DATA),
                    "-jobs", os.environ.get("SONGBIRD_JOBS", "4"),
                    "COMPILER_INDEX_STORE_ENABLE=NO",
                    *os.environ.get("SONGBIRD_SIM_BUILD_SETTINGS", "").split(),
                    "build",
                ],
                "Build",
                timeout=1200,
                log=log,
            )
        if result is None:
            return False
        app = DERIVED_DATA / "Build/Products/Debug-iphonesimulator/Songbird.app"
        return self.simctl(
            ["install", SIMULATOR, str(app)], "App installation", timeout=120
        ) is not None

    def container(self, timeout=5):
        result = self.simctl(
            ["get_app_container", SIMULATOR, BUNDLE_ID, "data"],
            "App data container lookup",
            timeout=timeout,
            capture=True,
            report=False,
        )
        if result is None or not result.stdout.strip():
            return None
        return Path(result.stdout.strip())

    def prepare_route(self, route):
        # A nonrunning app is already in the required state.
        self.simctl(
            ["terminate", SIMULATOR, BUNDLE_ID],
            "App termination",
            report=False,
        )
        container = self.container()
        if container is None:
            self.fail("Could not clear readiness marker for " + route + ".")
            return False
        try:
            (container / READY_MARKER).unlink()
        except FileNotFoundError:
            pass
        except OSError:
            self.fail("Could not clear readiness marker for " + route + ".")
            return False
        return True

    def wait_ready(self, route, timeout):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            remaining = deadline - time.monotonic()
            container = self.container(timeout=max(0.1, min(5, remaining)))
            if container is not None:
                try:
                    with (container / READY_MARKER).open(encoding="utf-8") as source:
                        marker = json.load(source)
                    if isinstance(marker, dict) and marker.get("route") == route:
                        status = marker.get("status")
                        if status == "ready":
                            return True
                        if status in ("timeout", "failed", "unsupported"):
                            # The app writes only a step name and an error type or code here.
                            reason = marker.get("reason")
                            detail = " (" + reason + ")" if isinstance(reason, str) and reason else ""
                            self.fail("Route reported " + status + ": " + route + detail + ".")
                        else:
                            self.fail("Invalid readiness status for " + route + ".")
                        return False
                except (OSError, UnicodeError, json.JSONDecodeError):
                    pass
            remaining = deadline - time.monotonic()
            if remaining > 0:
                time.sleep(min(0.25, remaining))
        self.fail("Readiness timed out for " + route + ".")
        return False

    def launch_route(self, route, reset=False, landscape=False, plain=False):
        is_onboarding = route in ONBOARDING_ROUTES
        reset = reset or is_onboarding
        marker_cleared = self.prepare_route(route)
        args = ["launch"]
        app_log = self.app_log
        if self.app_log_dir:
            # One file per route, so a later launch can't overwrite an earlier route's lines.
            app_log = os.path.join(self.app_log_dir, route.replace("/", "_").replace(":", "_") + ".log")
        if app_log:
            # The app's own stdout and stderr (DEBUG hitch and rebuild counts), never the tool's environment.
            args += ["--stdout=" + app_log, "--stderr=" + app_log]
        args += [SIMULATOR, BUNDLE_ID]
        if reset:
            args += ["-SongbirdUITestReset", "YES"]
        # Routes that start a song play at zero output volume (tests stay silent; the system volume is never
        # changed).
        args += ["-SongbirdDebugRoute", route, "-SongbirdDebugSilent"]
        if landscape:
            args += ["-SongbirdForceOrientation", "landscape"]
        if plain:
            args += ["-SongbirdDebugPlainJellyfin"]
        if self.network_log:
            args += ["-SongbirdNetworkLog", "YES"]
        if self.network_log_full:
            # Every request's exact path, timing and size (DEBUG), for timing pages; no headers or tokens.
            args += ["-SongbirdNetworkLog", "YES", "-SongbirdNetworkLogFull", "YES"]
        if self.subsonic_demo:
            args += ["-SongbirdDebugSubsonicDemo"]
        args += self.launch_args
        launched = self.simctl(
            args,
            "Launch for " + route,
            env=self.environment if is_onboarding or self.subsonic_demo else self.launch_environment,
        )
        if launched is not None and marker_cleared:
            # Account address selection and capability detection precede the
            # destination's own eight-second deadline.
            # An album download is ready when every song of it is on the phone.
            slow = reset or route.startswith(("wrong-song:", "play-from:"))
            self.wait_ready(route, 420 if route.startswith(("download-album", "download-playlist")) else 60 if slow else 30)

    def appearance(self, appearance, size):
        self.simctl(
            ["ui", SIMULATOR, "appearance", appearance],
            "Set appearance to " + appearance,
        )
        self.simctl(
            ["ui", SIMULATOR, "content_size", size],
            "Set text size to " + size,
        )

    def capture(self, number, route, pass_name):
        time.sleep(1.5 + self.hold)
        safe_route = re.sub(r"[^a-zA-Z0-9_-]+", "-", route).strip("-")
        filename = "{:02d}-{}-{}.png".format(number, safe_route, pass_name)
        destination = self.output / filename
        result = self.simctl(
            ["io", SIMULATOR, "screenshot", str(destination)],
            "Screenshot for " + route + " (" + pass_name + ")",
        )
        if result is not None and destination.is_file():
            self.count += 1
        elif result is not None:
            self.fail("Screenshot file is missing for " + route + ".")

    def run(self, routes, passes):
        needs_sign_in = not self.subsonic_demo and any(route not in SIGNED_OUT_ROUTES for route in routes)
        if needs_sign_in and not self.load_credentials():
            return
        if not self.build_and_install():
            return
        print("Skipping: " + ", ".join(SKIPPED_ROUTES), flush=True)
        for pass_name, appearance, size in passes:
            self.appearance(appearance, size)
            signed_in = self.keep_state
            for number, route in enumerate(ROUTES + tuple(sorted(set(routes) - set(ROUTES))), start=1):
                if route not in routes:
                    continue
                print("{:02d}: {} ({})".format(number, route, pass_name), flush=True)
                if route in SIGNED_OUT_ROUTES:
                    self.launch_route(route, landscape=pass_name == "dark-landscape")
                else:
                    self.launch_route(
                        route, reset=not signed_in, landscape=pass_name == "dark-landscape", plain=pass_name == "dark-plain"
                    )
                    signed_in = True
                # Failed or timed out routes still get a diagnostic screenshot.
                self.capture(number, route, pass_name)


def parse_arguments():
    import argparse
    parser = argparse.ArgumentParser(description="Capture the simulator route tour.")
    parser.add_argument("--routes", help="comma-separated routes (default: all)")
    parser.add_argument("--passes", help="comma-separated passes: " + ", ".join(p[0] for p in PASSES))
    parser.add_argument("--server", help="server address to sign in to instead of JELLYFIN_URL")
    parser.add_argument("--network-log", action="store_true", help="launch with -SongbirdNetworkLog YES (DEBUG request log)")
    parser.add_argument("--launch-args", default="", help="extra app launch arguments, e.g. \"-SongbirdDebugHitches -SongbirdDebugModeCycle\"")
    parser.add_argument("--hold", type=float, default=0, help="extra seconds to wait on each route before its screenshot")
    parser.add_argument("--app-log", help="file for the app's stdout and stderr (DEBUG hitch and rebuild counts)")
    parser.add_argument("--app-log-dir", help="folder for one stdout/stderr file per route")
    parser.add_argument("--network-log-full", action="store_true",
                        help="launch with -SongbirdNetworkLogFull YES (DEBUG: every request's path, timing and size)")
    parser.add_argument("--subsonic-demo", action="store_true",
                        help="sign in to Navidrome's public demo server (demo.navidrome.org) instead of the test account")
    parser.add_argument("--keep-state", action="store_true",
                        help="start from the app's saved state instead of signing in fresh: for checks that build on an "
                             "earlier run, such as pages after download-album:<n>@offline turned Offline mode on")
    parser.add_argument("--listener", choices=("1", "2", "owner"), default="1",
                        help="account: 1 = JELLYFIN_LISTENER_*, 2 = JELLYFIN_LISTENER2_*, owner = a real account, read-only "
                             "(JELLYFIN_ADMIN_*), allowed only on read-only routes and the dark pass")
    arguments = parser.parse_args()
    routes = set(ROUTES)
    if arguments.routes:
        routes = set(arguments.routes.split(","))
        # `now-playing-lyrics:<song id>` and `play-first-album:<song id>` play one song by its id, to look at real
        # lyrics in Now Playing or in the mini player; any id is accepted. `search-lyrics:<line>` and
        # `search-results:<text>` search anything. `artist-first:<artist id>` opens that artist's page, and
        # `wrong-song:<text>` the correction sheet for the first streamed song that search finds; `play-from:<text>`
        # the choice of its source.
        unknown = {
            route for route in routes - set(ROUTES) - set(PROBE_ROUTES)
            if not route.startswith((
                "now-playing-lyrics:", "now-playing-artwork:", "play-first-album:", "search-lyrics:", "search-results:",
                "artist-first:", "album-first:", "playlist-first:", "mix-first:", "genre-first:", "decade-first:",
                "download-album:", "download-playlist:", "wrong-song:",
                "play-from:",
            ))
        }
        if unknown:
            parser.error("unknown routes: " + ", ".join(sorted(unknown)))
    if arguments.listener == "owner":
        # Never anything destructive on a real account: an explicit read-only list, and no default "all routes".
        if not arguments.routes:
            parser.error("--listener owner needs --routes from the read-only list")
        unsafe = routes - set(OWNER_READ_ONLY_ROUTES)
        if unsafe:
            parser.error("not allowed on a real account: " + ", ".join(sorted(unsafe)))
        if arguments.passes != "dark":
            parser.error("--listener owner runs only --passes dark")
    if arguments.keep_state:
        if not arguments.routes:
            parser.error("--keep-state needs --routes")
        unsafe = routes - set(KEEP_STATE_ROUTES)
        if unsafe:
            parser.error("--keep-state opens only pages that change nothing: " + ", ".join(sorted(unsafe)))
    passes = PASSES
    if arguments.passes:
        names = arguments.passes.split(",")
        passes = tuple(p for p in PASSES if p[0] in names)
        if len(passes) != len(names):
            parser.error("unknown passes")
    return routes, passes, arguments.server, arguments.network_log, arguments.listener, arguments


def main():
    routes, passes, server, network_log, listener, arguments = parse_arguments()
    if not SIMULATOR:
        print("ERROR: set SONGBIRD_SIMULATOR to the simulator's UDID (xcrun simctl list devices).", file=sys.stderr)
        return 2
    try:
        output = create_output()
    except OSError:
        print("ERROR: Could not create the screenshot output directory.", file=sys.stderr)
        return 1
    tour = Tour(output, server=server, network_log=network_log, listener=listener)
    tour.launch_args = arguments.launch_args.split()
    tour.hold = arguments.hold
    tour.subsonic_demo = arguments.subsonic_demo
    tour.app_log = os.path.abspath(arguments.app_log) if arguments.app_log else None
    if arguments.app_log_dir:
        tour.app_log_dir = os.path.abspath(arguments.app_log_dir)
        os.makedirs(tour.app_log_dir, exist_ok=True)
    tour.network_log_full = arguments.network_log_full
    tour.keep_state = arguments.keep_state
    for name in ("SIGHUP", "SIGINT", "SIGTERM"):
        if hasattr(signal, name):
            signal.signal(getattr(signal, name), interrupt)
    try:
        tour.run(routes, passes)
    except (TourInterrupted, KeyboardInterrupt):
        tour.fail("Tour interrupted.")
    except Exception:
        # Do not include exception details that may contain account values.
        tour.fail("Tour stopped unexpectedly.")
    finally:
        try:
            tour.appearance("light", "large")
        except (TourInterrupted, KeyboardInterrupt):
            tour.fail("Simulator appearance restoration was interrupted.")
        finally:
            print("Screenshots: " + str(output), flush=True)
            print("PNG count: " + str(tour.count), flush=True)
    return 1 if tour.failures else 0


if __name__ == "__main__":
    sys.exit(main())
