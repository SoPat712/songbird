# Working on Songbird

Guidance for anyone, human or coding assistant, changing this repository. Start with `README.md` for what the app
does and `docs/ARCHITECTURE.md` for how it fits together.

## Local notes first

If `docs/notes/AGENTS.md` exists on your machine, read it before anything else: it holds the maintainer's local
working notes and takes precedence over this file. The folder isn't part of the repository.

## Build and test

- Toolchain: Xcode 27 (the app runs on iOS 26 and later), and [mise](https://mise.jdx.dev) for the pinned Tuist version.
- Generate the workspace: `mise install`, `mise exec -- tuist install`, `mise exec -- tuist generate`.
- Unit tests run natively on macOS, without a simulator: `scripts/test-mac.sh` (extra arguments go to
  `xcodebuild`, e.g. `-only-testing:SongbirdTests/PersistenceTests`). Run the smallest set that proves a change,
  then the full suite once.
- Format with `scripts/format.sh` and check with `scripts/lint.sh` (swift-format and SwiftLint, as CI runs them)
  before committing.
- Device builds: `scripts/build-device.sh`, with `SONGBIRD_DEVELOPMENT_TEAM` set (see below).
- Before uploading a build: `scripts/check-privacy-manifests.py <Songbird.app>` compares each binary with its
  `PrivacyInfo.xcprivacy`. A module that starts reading file dates, disk space, uptime or `UserDefaults` has to state it.
- Screens without a server: DEBUG builds open any screen directly with `-SongbirdDebugRoute <route>`;
  `scripts/sim-tour.py` builds for the simulator and screenshots every route. The `fixture-*` routes need no
  server or account.

## Machine-specific settings

Nothing tied to one machine or person lives in the repository. Scripts read these from the environment or from
`~/.config/songbird/local.env` (`KEY=value` lines):

| Setting | Used by |
| --- | --- |
| `SONGBIRD_DEVELOPMENT_TEAM` | your Apple developer team ID, for device builds |
| `SONGBIRD_DEVICE_ID` | the iPhone's UDID, for the on-device test scripts |
| `SONGBIRD_SIMULATOR` | the simulator's UDID, for `sim-tour.py` |
| `SONGBIRD_TEST_SERVER`, `SONGBIRD_TEST_ACCOUNTS` | a test server and a file with its test accounts |

## Code conventions

- Swift 6 with complete strict concurrency; SwiftUI with Observation; actors for the audio engine, caches and
  the database. No third-party architecture frameworks.
- Package dependencies are limited to GRDB, Apple's OpenAPI runtime and HTTP types. Code adopted from other
  projects is copied into its own module with its license beside it (for example `Modules/SubsonicAPI`).
  Every package and copied project needs its license text in `App/Resources/Licenses` and an entry in
  `App/Sources/Settings/SourceLicenseDocuments.swift`.
- Every feature has to work on a plain Jellyfin or OpenSubsonic server. Features that need allstarr stay behind
  the server's announced capabilities and disappear cleanly when it isn't there.
- Comments explain why the code is the way it is. Keep them about the code: no names, dates of conversations or
  ticket numbers.
- Animations and lyrics must hold the display's full frame rate; measure before claiming a speed-up.
- Tests and debug tours never play audio out loud: launch with `-SongbirdDebugSilent`.

## Website

- GitHub Pages builds https://projects.joshpatra.me/songbird/ from `docs/` with Jekyll; a push to the published branch
  is online minutes later. Preview it with the `github-pages` gem:
  `bundle exec jekyll serve --source docs --destination <folder outside the repo>`.
- Words and layout are apart. The front page's texts are in `docs/_data/home.yml`, the menu and foot in
  `docs/_data/frame.yml`, the player drawing's songs in `docs/_data/songs.yml`. Guides, support and privacy are their own
  text files with their title and description at the top. Check a new text at 390, 820 and 1440 points wide.
- App pictures go in `docs/images/screens/` under the name `index.html` gives them, as WebP: `name.webp`, or
  `name-light.webp` and `name-dark.webp`. A marked place shows until the file is there. They show only albums listed in
  `docs/_data/albums.yml`, whose licenses allow it (CC BY or CC0, never NC or ND), and made-up accounts. The credits page
  is made from that list.
- `app_store` in `docs/_data/links.yml` is empty until the app is in the store; the store buttons appear with it.
- No scripts, fonts or trackers from elsewhere. `/support/` and `/privacy/` are linked from the app, the front page
  and `/credits/` from allstarr: all four keep their addresses.

## Commits and privacy

- Small commits on a branch. Every subject follows [Conventional Commits](https://www.conventionalcommits.org):
  `type(scope): summary`, with an optional scope (`player`, `search`, `cast`, …) and one of these types: `feat`, `fix`,
  `perf`, `refactor`, `docs`, `test`, `build`, `ci`, `chore`, `revert`. A breaking change gets a `!` before the colon.
  The body says why the change is needed. No assistant attribution or co-author trailers.
- Never commit personal information: device IDs or names, home-network addresses, server hostnames, account
  IDs, signing team IDs, credentials, or real listening data. Use made-up values such as `192.168.1.20` and
  `jfm.example.com` in tests and previews.
- Credentials and test accounts never enter the repository, logs or screenshots.
