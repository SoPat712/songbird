# Architecture

A quick tour of how Songbird is put together, so you know where to look. It's a SwiftUI app split into local
frameworks. The project is described in Swift with [Tuist](https://tuist.dev) (`Project.swift`), and the Xcode project
and workspace get generated from that, so they're never committed.

## Targets

| Target | What it is |
| --- | --- |
| `Songbird` | The iPhone and iPad app: screens, navigation, CarPlay scene, App Intents and Siri. Code in `App/Sources`, one folder per area (Home, Library, Search, Now Playing, For You, Settings, …). |
| `SongbirdWidgets` | Home Screen and Lock Screen widgets, Control Center controls and the lyrics Live Activity (`Extensions/Widgets`). |
| `SongbirdWatch`, `SongbirdWatchWidgets` | The Apple Watch app (now playing, lyrics, up next, library) and its Smart Stack card (`Watch/`). |
| `SongbirdTests`, `PlaybackEngineTests` | Unit tests. Most modules also build for macOS so these run natively, without a simulator. Plain logic from the app is symlinked into `Tests/SongbirdTests`. |
| `SongbirdUITests` | On-device tests for touch and hitch measurements. |

## Modules

| Module | Responsibility |
| --- | --- |
| `SongbirdModels` | Protocol-neutral domain types shared by everything: songs, albums, artists, playlists, lyrics, server capabilities, widget snapshots. |
| `ServerKit` | Talking to servers: the `MusicServer` abstraction with Jellyfin, OpenSubsonic and allstarr implementations, sign-in and Quick Connect, address probing, certificate trust, the keychain token store, network monitoring, lyrics from LRCLIB, and caches for lyrics and item details. |
| `JellyfinAPI` | Jellyfin client generated from Jellyfin's OpenAPI document (`APIs/jellyfin`). |
| `AllstarrAPI` | allstarr client generated from its OpenAPI document (`APIs/allstarr`). |
| `SubsonicAPI` | Subsonic and OpenSubsonic client, adapted from [SwiftSonic](https://github.com/MathieuDubart/SwiftSonic) (MIT, license in the folder). |
| `Persistence` | SQLite through GRDB: accounts, settings, downloads, earlier queues and cached item details. |
| `PlaybackEngine` | The audio engine on `AVAudioEngine`: progressive streaming into a cache with byte-range seeking, gapless playback, crossfade, loudness normalization, the 10-band equalizer, and karaoke stem playback. |
| `Player` | Everything above the engine: the queue, playback state, Now Playing and remote commands, downloads and offline mode, scrobbling, and library browsing requests. |
| `LyricsKit` | Lyric parsing (line, word and syllable timing, singers, background vocals), the timeline, and the motion model the lyrics view animates with. |
| `DesignSystem` | Design tokens and shared components, including the views the Live Activity draws. |
| `Ambience` | The animated background behind Now Playing, built from the cover's colors and moved by the music's levels. |
| `CastKit` | A Google Cast (v2) protocol implementation: discovery, the TLS channel, device authentication and media control. |
| `Casting` | Casting from the player to Cast devices: sessions, streams and volume. |
| `CarPlayContent` | Layout and paging for the CarPlay templates. |
| `WatchLink` | Messages and state shared between the phone and the Watch. |

## Principles

- **Plain servers first.** Everything works on Jellyfin or an OpenSubsonic server like Navidrome. allstarr features only
  show up when the server says it has them, and disappear cleanly when it doesn't.
- **Swift concurrency throughout.** Swift 6 with complete strict concurrency; the engine, caches and database are
  actors; screens use `@Observable` models passed through the SwiftUI environment.
- **Few dependencies.** GRDB, Apple's OpenAPI runtime and HTTP types. No analytics, crash reporting or advertising
  SDKs.
- **Debug routes.** DEBUG builds open any screen directly (`-SongbirdDebugRoute <route>`), with fixture data for
  the ones that need no server, so screens can be checked and screenshotted in the simulator.

## Privacy manifests

The app, widgets and Watch app each have a `PrivacyInfo.xcprivacy`, and so does every framework that calls one of the
APIs Apple wants a reason for (`Modules/<name>/Resources`). If a module starts using `UserDefaults`, file dates, system
uptime or free disk space, add it there and in `Project.swift`.

## Regenerating the API clients

`scripts/generate-api-clients.sh` cleans the OpenAPI documents in `APIs/` (`scripts/sanitize-openapi.py`) and
regenerates `JellyfinAPI` and `AllstarrAPI` with Apple's swift-openapi-generator (`Tools/OpenAPIGen`).
