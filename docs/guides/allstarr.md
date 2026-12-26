---
layout: page
title: What allstarr adds to Songbird
heading: What allstarr adds
description: "allstarr is an optional, self-hosted add-on for a Jellyfin server. What Songbird does with it, how to connect to it, and what stays the same without it."
lede: An optional add-on for a Jellyfin server. Songbird is complete without it.
order: 3
permalink: /guides/allstarr/
---

[allstarr](https://projects.joshpatra.me/allstarr/) is a free, open-source server you run yourself. It sits in front of
your Jellyfin server: apps sign in to allstarr, and your own library keeps working as before. Songbird comes from the
same developer, and uses more of allstarr than other apps can.

## What you get

**For You.** A tab with mixes made from your listening, new releases from the artists you follow, and your listening
stats, with a recap of the year.

**One search.** Results from your library and from the music services connected to your server, together. A song you own
plays from your own files.

**More lyrics.** allstarr looks in more places than your server alone, so more songs have lyrics, and more of them go
word by word. You can also find a song by a line you remember.

**A way to fix things.** When the wrong recording plays or the lyrics belong to another song, pick the right one from
the song's menu, or report a problem to whoever runs the server.

**Karaoke.** Songbird takes the singer's voice out, or turns it down, on your iPhone. Nothing is uploaded. It appears
when your server offers the karaoke model: download the model in Settings, under Karaoke, and open Songbird again. Then
tap the microphone in Now Playing.

**Smaller things.** Now Playing shows which service a song comes from, sharing a song shares a link to
its page on song.link, and your server does the scrobbling.

## Set it up

1. Install allstarr version 3, which is in public beta. Its
   [own site](https://projects.joshpatra.me/allstarr/#install) shows how.
2. In allstarr's dashboard, open Settings, then Apps, and turn on Apps built for Allstarr. It's off to begin with, and
   without it Songbird sees a plain Jellyfin server.
3. In Songbird, sign in with allstarr's address instead of Jellyfin's, with your usual Jellyfin name and password.
   [Connect your server](../connect/) has the details.

Songbird finds allstarr by itself, and the For You tab appears.

## Without it

None of the above shows up, and nothing is missing where it would have been. On a plain Jellyfin server Home still has
mixes, which Songbird makes from the songs you play most.
