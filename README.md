<div align="center">

<img src="App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" alt="Songbird app icon">

# Songbird

**A music app for your own server, made for iPhone, iPad, Apple Watch and CarPlay.**

Jellyfin · OpenSubsonic (Navidrome and friends) · [allstarr](https://github.com/SoPat712/allstarr)

[Website](https://projects.joshpatra.me/songbird/) · [Guides](https://projects.joshpatra.me/songbird/guides/) · [Support](https://projects.joshpatra.me/songbird/support/)

![iOS 26+](https://img.shields.io/badge/iOS-26%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![License: AGPL v3](https://img.shields.io/badge/license-AGPL--3.0-5B3FE0)](LICENSE)

</div>

<p align="center">
  <img src="docs/images/player.png" width="23%" alt="Now Playing with a big cover, the song's name, the line being sung and the playback controls">
  <img src="docs/images/up-next.png" width="23%" alt="Up Next: the next song on a card, the songs after it, and buttons for Shuffle, Repeat and Autoplay">
  <img src="docs/images/for-you-mixes.png" width="23%" alt="For You with allstarr: daily mixes, mixes made for you and new releases">
  <img src="docs/images/search.png" width="23%" alt="Search before anything is typed: colored tiles for decades and for genres such as Folk, Electronic and Jazz">
</p>

<p align="center"><sub>The albums in the pictures are real: <a href="https://projects.joshpatra.me/songbird/credits/">who made them</a>.</sub></p>

I wanted a music app for my own server that felt like it actually belonged on the iPhone, so I built one. It's native
all the way through: Liquid Glass, Dynamic Type, VoiceOver, the Lock Screen and Dynamic Island, widgets, Siri, CarPlay
and the Watch. It only talks to the server you sign in to and whatever else you turn on yourself, so there's no account
to make, no analytics and no tracking.

> **Get it:** Songbird is on its way to the App Store. It'll be free, with no ads and nothing to unlock.

## Features

**Playback**
- Gapless playback, crossfade (it stays out of the way on live and continuous albums), and loudness normalization by
  track or album
- A 10-band equalizer with presets, separate streaming quality for Wi-Fi and cellular, a download quality, and a
  low-data mode
- Streams start fast and seeking is instant thanks to a progressive cache; sleep timer; AirPlay and Google Cast

**Lyrics**
- Word-by-word synced lyrics with duets, singer labels and background vocals. Tap a line to jump to it
- On-device lyrics translation, and the current line on the Lock Screen and in the Dynamic Island if you want it
- Without allstarr, lyrics your server doesn't have can come from [LRCLIB](https://lrclib.net), once you turn that on

**Now Playing**
- A background made from the cover's colors that moves with the music
- Pull the lyrics up to fill the screen, and swipe the controls away when you want more room. Drag the big cover
  sideways for liner notes
- With the phone on its side, drag a line to size the cover, pinch the lyrics, and arrange the page the way you like it
- An Apple-style queue with a page of its own (Playing Next, Continue Playing, Autoplay), and swipe gestures you can
  change

**Library and offline**
- Home, Library, Search and playlists, with favorites, recently played and recently added
- Download songs, albums and playlists, have your favorites download themselves, plus an offline mode and a storage
  manager
- Multiple accounts and servers, each with as many addresses as you want (Songbird uses whichever one answers), and
  Quick Connect both ways: sign in with a code, or approve one from another device

**Everywhere else**
- CarPlay, an Apple Watch app with lyrics and controls, Home Screen and Lock Screen widgets, Control Center, Siri and
  Shortcuts, Driving Mode, and an iPad layout
- Scrobbling to ListenBrainz

**With allstarr**

If your Jellyfin server runs [allstarr](https://github.com/SoPat712/allstarr) (my other project!), Songbird gets a For
You tab with mixes made for you, new releases from artists you follow and listening stats. It also shows where each
song is actually playing from, lets you fix a wrong song or wrong lyrics, and makes a link when you share a song. If
your server offers the karaoke model, Songbird removes the singer's voice right on your phone, so you can sing over the
song. Without allstarr none of that shows up, and every screen still looks complete. Plain Jellyfin and Navidrome always
come first.

## Requirements

- An iPhone or iPad on iOS 26 or later, and an Apple Watch on watchOS 26 or later for the Watch app
- A [Jellyfin](https://jellyfin.org) server, or a server that speaks the [OpenSubsonic](https://opensubsonic.netlify.app)
  API like [Navidrome](https://www.navidrome.org)

## Building

You'll need Xcode 27 and [mise](https://mise.jdx.dev).

```bash
git clone https://github.com/SoPat712/songbird.git
cd songbird
mise install                       # the pinned Tuist version
mise exec -- tuist install         # Swift package dependencies
mise exec -- tuist generate        # generates and opens Songbird.xcworkspace
```

The `Songbird` scheme runs on a simulator right away. To run it on your own iPhone, pick your team under Signing &
Capabilities, or set `SONGBIRD_DEVELOPMENT_TEAM` and run `scripts/build-device.sh`. [CONTRIBUTING.md](CONTRIBUTING.md)
has the tests, debug routes and conventions, and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the code
fits together.

## Privacy

Songbird connects to the servers you add, and nothing else unless you use it (scrobbling, casting, lyrics from LRCLIB).
No analytics, crash reporting or ad SDKs, and your passwords and tokens stay in the Keychain. Your music is your
business!

## Contributing

Bug reports, ideas and pull requests are all welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first, and if you
find a security problem, report it privately like [SECURITY.md](SECURITY.md) says (please don't open an issue for it).

## Support

Songbird is free and open source, and it'll stay that way. If you enjoy it and want to help out, you can support it on
[GitHub Sponsors](https://github.com/sponsors/SoPat712), [Ko-fi](https://ko-fi.com/joshpatra) or
[Buy Me a Coffee](https://buymeacoffee.com/treeman183). Thank you!

## License

Songbird is licensed under the [GNU Affero General Public License v3.0](LICENSE), with an
[additional permission](LICENSE-EXCEPTION.md) that lets it ship through app stores as long as the source stays
available. Code adapted from other projects keeps its own license in its folder, and the app shows every license under
Settings › Source code & licenses.
