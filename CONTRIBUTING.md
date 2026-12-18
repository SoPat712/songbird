# Contributing to Songbird

Thanks for helping. Bug reports, ideas and pull requests are all welcome. Everyone taking part follows the
[code of conduct](CODE_OF_CONDUCT.md).

## Reporting a bug or asking for a feature

Open an issue with the matching template. For a bug, say which server you use (Jellyfin, Navidrome or another
OpenSubsonic server, with or without allstarr) and its version, your device and iOS version, and the steps that
show the problem. Leave out server addresses, account names and anything else personal. Security problems go
through [SECURITY.md](SECURITY.md) instead.

## Setting up

```bash
mise install
mise exec -- tuist install
mise exec -- tuist generate
```

The generated `Songbird.xcworkspace` builds for the simulator without any signing setup. For your own iPhone, pick
your team in Xcode, or put it in `~/.config/songbird/local.env` and use the script:

```bash
# ~/.config/songbird/local.env (never committed)
SONGBIRD_DEVELOPMENT_TEAM=ABCDE12345
SONGBIRD_DEVICE_ID=<your iPhone's UDID>       # only for the on-device test scripts
SONGBIRD_SIMULATOR=<simulator UDID>             # for scripts/sim-tour.py
SONGBIRD_TEST_SERVER=http://192.168.1.20:8096   # a test server, for tours that sign in
SONGBIRD_TEST_ACCOUNTS=$HOME/.config/songbird/test-accounts.env
```

```bash
scripts/build-device.sh
```

Device builds use bundle identifiers under `me.joshpatra.songbird`. To sign with your own team, change the
identifiers and app groups in `Project.swift` locally, and don't commit that change.

## Testing

- `scripts/test-mac.sh` runs every unit test natively on macOS, with no simulator. Pass `-only-testing:` to run
  just the suite you're working on, then run everything once before you open a pull request.
- DEBUG builds open any screen directly: launch with `-SongbirdDebugRoute <route>`. The `fixture-*` routes show
  sample data and need no server; `scripts/sim-tour.py --routes fixture-lyrics,fixture-home` screenshots them in
  the simulator.
- Anything that plays audio in a test or a tour launches with `-SongbirdDebugSilent`.

## Formatting and lint

- `scripts/format.sh` formats every Swift file with swift-format (it ships with Xcode; settings in `.swift-format`).
- `scripts/lint.sh` runs the same checks as CI: swift-format in lint mode and SwiftLint (pinned in `mise.toml`,
  settings in `.swiftlint.yml`). Findings that predate the linter are kept in `.swiftlint-baseline.json`; new code
  shouldn't add to them. Silence a rule only on the line that needs it, with the reason:
  `// swiftlint:disable:next force_unwrapping - the literal is a valid URL`.
- The generated API clients (`Modules/*API/Sources/Generated`) and the copied-in SwiftSonic source
  (`Modules/SubsonicAPI`) are left as their generator or upstream wrote them. Change the spec in `APIs/` and run
  `scripts/generate-api-clients.sh` instead of editing generated code.
- The whole tree was reformatted in one commit, listed in `.git-blame-ignore-revs`; run
  `git config blame.ignoreRevsFile .git-blame-ignore-revs` so blame skips it.

## Pull requests

- Keep each pull request to one change, with a description of what it does and how you checked it. Include
  before and after screenshots for anything visible, in light and dark mode.
- Follow the existing style: Swift 6 strict concurrency, SwiftUI with Observation, system components and Dynamic
  Type, VoiceOver labels on everything interactive.
- Features must work on a plain Jellyfin or OpenSubsonic server. Anything that needs allstarr stays behind the
  server's announced capabilities.
- New dependencies need a good reason; Songbird deliberately has very few.
- Don't commit personal data: real server addresses, account names, device IDs, signing teams or credentials.
  Tests and previews use made-up values like `jfm.example.com`.

By contributing, you agree that your contribution is licensed under the project's license, the AGPL-3.0 with the
additional permission in [LICENSE-EXCEPTION.md](LICENSE-EXCEPTION.md).
