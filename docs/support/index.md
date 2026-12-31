---
layout: page
title: Songbird support
heading: Support
description: Help with Songbird, answers to common questions, and how to get in touch.
lede: Something not working, or an idea for Songbird? Get in touch.
permalink: /support/
---

- Email: [songbird@joshpatra.me](mailto:songbird@joshpatra.me)
- Bug reports and ideas: [GitHub issues](https://github.com/SoPat712/songbird/issues)

For a problem, please include Songbird's version (at the bottom of Settings), your server type and version, your device
and iOS version, and the steps that lead to it. Leave out passwords and server addresses.

On this page:
{: .jumps}

- toc
{:toc .jumps}

## Connecting

You need an iPhone or iPad on iOS 26 or later, and a music server you can reach: [Jellyfin](https://jellyfin.org) 10.9
or later, or a server that speaks OpenSubsonic, such as [Navidrome](https://www.navidrome.org). Songbird doesn't include
any music.

[Connect your server](../guides/connect/) covers addresses, HTTPS, Quick Connect, certificates you made yourself,
servers behind a sign-in page, and using more than one server.

### Songbird can't reach my server

Check that the address opens in Safari on the same device. If the server is at home, also check that Songbird may use
your network: in iOS Settings, open Privacy & Security, then Local Network. The guide explains
[each message](../guides/connect/#if-it-doesnt-connect).

## Now Playing

### The controls are gone

A swipe down puts them away, and while the lyrics fill the screen they leave by themselves. Tap the small arrow at the
bottom to bring them back. With your iPhone on its side they fade, and leave the cover, after a few seconds; tap the
cover to see them again.

### How do I make the lyrics or the cover bigger?

Hold your iPhone upright and pull up on the cover to fill the screen with lyrics; tap the small cover to go back. With
your iPhone on its side, drag the line beside the cover, or pinch the lyrics. Touch and hold the cover there to move the
buttons, swap the sides or change the size of the lyrics.

### Where are the liner notes?

On the back of the cover. Drag the big cover sideways, or tap •••, then Liner Notes. On iPad, tap the cover.

### Where is Driving Mode?

Tap ••• in Now Playing, then Driving Mode. On iPad, tap the car.

## Playing music

### A song says "Waiting for connection"

Your iPhone lost its connection while the song was loading. Songbird keeps trying and goes on when the connection is
back. After half a minute it plays the next song in the queue that is already on your iPhone, if there is one.

### A song says "Waiting for the server" or that a service is busy

Your server answered but couldn't fetch the song yet, usually because a streaming service it uses is busy. Songbird
keeps trying; nothing is wrong with your connection.

### How do I play on AirPlay or Google Cast speakers?

Tap the AirPlay button and pick a device. It's at the top of Home and at the bottom left of Now Playing, and shows your
headphones or speaker while one is connected. With your iPhone on its side it can be in the ••• menu instead, as
Play On….

### My Cast speaker isn't in the list

It needs to be on the same network as your iPhone, and Songbird needs to be allowed to look for it: in iOS Settings,
open Privacy & Security, then Local Network, and turn on Songbird.

### Where are the equalizer, crossfade and volume leveling?

In Settings, which opens from your picture at the top of the screen. Volume leveling is called Loudness there.

### My car shows the wrong cover, or none

Many Bluetooth car stereos read the cover only when a song changes. Songbird sends it with the song's name, but some
stereos still show it late or not at all.

### How do I use Siri?

Turn on Siri in Songbird's Settings. Then say, for example, "Shuffle my favorites in Songbird", or ask for a playlist by
its name.

### Can Songbird scrobble?

Yes, to ListenBrainz: open Settings, then Scrobbling. With allstarr, your server does it. Songbird also tells your server
what you play, so scrobbling you set up there keeps working.

## Lyrics

### Why do some songs have no lyrics, or no word-by-word timing?

Lyrics come from your server first. On Jellyfin, songs show word-by-word timing when the lyrics have it, and line by
line otherwise. Navidrome and other OpenSubsonic servers send the timing of whole lines only.

For songs without timed lyrics, Songbird can also look on LRCLIB, a free collection anyone can add to. Many of its
lyrics go word by word. Turn on Lyrics from LRCLIB in Settings, under Now Playing & lyrics. With
[allstarr](../guides/allstarr/) you won't see that switch, because your server looks in more places by itself.

### Can I see lyrics on the Lock Screen?

Yes. In Settings, set Lyrics on the Lock Screen to Always, or to With CarPlay to see them only while you're in the car.
They show in the Dynamic Island too.

### Can lyrics be translated?

Yes. While they show, tap the translate button in Now Playing. Your iPhone translates them itself, and iOS may ask to
download a language first.

### What is karaoke mode?

It removes the singer's voice on your iPhone, so you can sing along over the music. It needs a server with allstarr;
[the guide](../guides/allstarr/) says how to turn it on.

## Downloads

[Downloads and offline listening](../guides/offline/) covers downloading, quality, Offline mode and saving space.

### Songs I downloaded won't play offline

Downloads belong to the account they were made with. Check that account is the one selected.

### How do I save mobile data?

Settings has a streaming quality for Wi-Fi and one for cellular, a low-data mode, and an Offline mode that plays only
what is on your device.

## Apple Watch

### How do I get the Watch app?

It comes with Songbird. If it isn't on your watch, open the Watch app on your iPhone and install Songbird from the list
of available apps. It needs watchOS 26 or later.

## Other questions

### What is allstarr?

An optional add-on for a Jellyfin server. Without it, every screen still works. [What allstarr adds](../guides/allstarr/)
has the details.

### Does a tip unlock anything?

No. Songbird is free, with every feature for everyone.

### Does Songbird collect anything about me?

No. It talks only to the servers you add, plus scrobbling, casting or lyrics from LRCLIB if you use them. There's no
analytics or tracking. The [privacy policy](../privacy/) has the details.
