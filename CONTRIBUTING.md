# Contributing to Songbird

Thanks for wanting to help! Bug reports, ideas and pull requests are all welcome. Everyone here follows the
[code of conduct](CODE_OF_CONDUCT.md), so please be nice.

## Bugs and feature ideas

Open an issue with the matching template. For a bug, tell me which server you use (Jellyfin, Navidrome or another
OpenSubsonic server, with or without allstarr) and its version, your device and iOS version, and the steps that make it
happen. Please leave out server addresses, account names and anything else personal. Security problems go through
[SECURITY.md](SECURITY.md), not an issue.

## Setting up

```bash
mise install
mise exec -- tuist install
mise exec -- tuist generate
```

The generated `Songbird.xcworkspace` builds for the simulator with no signing setup at all. For your own iPhone, pick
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

Device builds use bundle identifiers under `me.joshpatra.songbird`. To sign with your own team, change the identifiers
and app groups in `Project.swift` locally, and just don't commit that change.

## Testing

- `scripts/test-mac.sh` runs every unit test natively on macOS, no simulator needed. Pass `-only-testing:` to run just
  the suite you're working on, then run everything once before you open a pull request.
- Some files in `Tests/SongbirdTests` are symlinks to app sources: the app itself doesn't build for macOS, so plain
  logic is compiled straight into the tests. To test another such file, link it the same way, and keep it free of
  UIKit.
- DEBUG builds can open any screen directly: launch with `-SongbirdDebugRoute <route>`. The `fixture-*` routes use
  sample data and don't need a server, and `scripts/sim-tour.py --routes fixture-lyrics,fixture-home` screenshots them
  in the simulator.
- Anything that plays audio in a test or a tour launches with `-SongbirdDebugSilent`. Nobody wants a test blasting
  music!

## Formatting and lint

- `scripts/format.sh` formats every Swift file with swift-format (it comes with Xcode; settings are in `.swift-format`).
- `scripts/lint.sh` runs the same checks CI does: swift-format in lint mode, then SwiftLint (pinned in `mise.toml`,
  settings in `.swiftlint.yml`). Findings from before the linter existed live in `.swiftlint-baseline.json`, and new
  code shouldn't add to them. If you really need to silence a rule, do it on that one line and say why:
  `// swiftlint:disable:next force_unwrapping - the literal is a valid URL`.
- The generated API clients (`Modules/*API/Sources/Generated`) and the copied-in SwiftSonic code (`Modules/SubsonicAPI`)
  stay exactly how their generator or upstream wrote them. Change the spec in `APIs/` and run
  `scripts/generate-api-clients.sh` instead of editing generated code.
- The whole tree got reformatted in one commit, which is listed in `.git-blame-ignore-revs`. Run
  `git config blame.ignoreRevsFile .git-blame-ignore-revs` so blame skips it.

## Pull requests

- One change per pull request please, with a description of what it does and how you checked it. If it changes
  anything you can see, add before and after screenshots in light and dark mode.
- Follow the existing style: Swift 6 strict concurrency, SwiftUI with Observation, system components and Dynamic Type,
  and VoiceOver labels on everything you can tap.
- Everything has to work on a plain Jellyfin or OpenSubsonic server. Anything that needs allstarr stays behind the
  capabilities the server announces.
- New dependencies need a really good reason. Songbird has very few on purpose. One that does go in, or a new version
  of one, brings its license text along in `App/Resources/Licenses`.
- Don't commit personal data: real server addresses, account names, device IDs, signing teams or credentials. Tests
  and previews use made-up values like `jfm.example.com`.

By contributing, you agree that your contribution is licensed under the project's license, the AGPL-3.0 with the
additional permission in [LICENSE-EXCEPTION.md](LICENSE-EXCEPTION.md).
