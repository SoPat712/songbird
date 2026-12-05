<div align="center">

<img src="App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" alt="Songbird app icon">

# Songbird

**A native music player for iPhone, iPad, Apple Watch and CarPlay that plays from your own server.**

Jellyfin · OpenSubsonic (Navidrome and friends) · [allstarr](https://github.com/SoPat712/allstarr)

![iOS 26+](https://img.shields.io/badge/iOS-26%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![License: AGPL v3](https://img.shields.io/badge/license-AGPL--3.0-5B3FE0)](LICENSE)

</div>

<p align="center">
  <img src="docs/images/home.png" width="23%" alt="Home">
  <img src="docs/images/now-playing-lyrics.png" width="23%" alt="Now Playing with synced lyrics">
  <img src="docs/images/queue.png" width="23%" alt="Playing Next and Continue Playing">
  <img src="docs/images/for-you.png" width="23%" alt="For You, with allstarr">
</p>

<p align="center"><sub>Screenshots show the app's built-in sample data.</sub></p>

Songbird is built entirely with Apple's own frameworks to feel like it belongs on the system: Liquid Glass,
Dynamic Type, VoiceOver, the Lock Screen and Dynamic Island, widgets, Siri, CarPlay and the Watch. It talks only to
the server you sign in to. There is no account to create, no analytics and no tracking.

> **Status:** in active development and not yet on the App Store. You can build it from source today.

## Features

**Playback**
- Gapless playback, crossfade that steps aside inside live and continuous albums, and loudness normalization by
  track or album
- A 10-band equalizer with presets, separate streaming and download quality for Wi-Fi and cellular, and a
  low-data mode
- Streams start fast and seek instantly through a progressive cache; sleep timer; AirPlay and Google Cast

**Lyrics**
- Word-by-word synced lyrics with duets, singer labels and background vocals; tap a line to jump to it
- Karaoke: on-device vocal removal, so you can sing over the song
- Lyrics translation on the device, and the current line on the Lock Screen and in the Dynamic Island (optional)

**Now Playing**
- A living background drawn from the cover's colors that moves with the music
- Liner notes on the back of the cover, an Apple-style queue (Playing Next, Continue Playing, Autoplay), and
  swipe gestures you can set

**Library and offline**
- Home, Library, Search and playlists, with favorites, recently played and new releases
- Downloads of songs, albums and playlists, favorites that download themselves, offline mode and a storage
  manager
- Several accounts and servers, each with as many addresses as you like (the reachable one is used); Quick
  Connect sign-in

**Everywhere**
- CarPlay, an Apple Watch app with lyrics and controls, Home Screen and Lock Screen widgets, Control Center,
  Siri and Shortcuts, Driving mode, and an iPad layout
- Scrobbling to Last.fm and ListenBrainz, and song links to share

**With allstarr**

When your Jellyfin server runs [allstarr](https://github.com/SoPat712/allstarr), Songbird lights up a For You tab:
mixes made for you, new releases from artists you follow, listening stats, where each song plays from, and ways to
fix a wrong song or wrong lyrics. Without allstarr none of it shows, and every screen still looks complete.

## Requirements

- iPhone or iPad on iOS 26 or later; Apple Watch on watchOS 26 or later for the Watch app
- A [Jellyfin](https://jellyfin.org) server, or a server that speaks the [OpenSubsonic](https://opensubsonic.netlify.app)
  API such as [Navidrome](https://www.navidrome.org)

## Building

You need Xcode 27 (iOS 26 SDK or later) and [mise](https://mise.jdx.dev).

```bash
git clone https://github.com/SoPat712/songbird.git
cd songbird
mise install                       # the pinned Tuist version
mise exec -- tuist install         # Swift package dependencies
mise exec -- tuist generate        # generates and opens Songbird.xcworkspace
```

Run the `Songbird` scheme on a simulator straight away. To run on your own iPhone, pick your team under
Signing & Capabilities, or set `SONGBIRD_DEVELOPMENT_TEAM` and use `scripts/build-device.sh`.
[CONTRIBUTING.md](CONTRIBUTING.md) covers tests, debug routes and the project's conventions, and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the code is organized.

## Privacy

Songbird connects to the servers you add and to nothing else unless you turn it on (scrobbling, casting, song
links). It has no analytics, crash-reporting or advertising SDKs, and your passwords and tokens stay in the
Keychain.

## Contributing

Bug reports, ideas and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first, and report
security issues privately as described in [SECURITY.md](SECURITY.md).

## Support

Songbird is free and open source. If you enjoy it, you can support its development on
[GitHub Sponsors](https://github.com/sponsors/SoPat712), [Ko-fi](https://ko-fi.com/joshpatra) or
[Buy Me a Coffee](https://buymeacoffee.com/treeman183).

## License

Songbird is licensed under the [GNU Affero General Public License v3.0](LICENSE), with an
[additional permission](LICENSE-EXCEPTION.md) that allows distribution through app stores as long as the source
stays available. Code adapted from other projects keeps its own license in its folder.
