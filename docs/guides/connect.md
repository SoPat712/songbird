---
layout: page
title: Connect Songbird to your server
heading: Connect your server
description: "How to sign in to a Jellyfin, Navidrome or other OpenSubsonic server with Songbird: the address, Quick Connect, a second address for home, certificates and protected servers."
lede: What to type, how to sign in, and what to do when your server doesn't answer.
order: 1
permalink: /guides/connect/
---

You need an iPhone or iPad on iOS 26 or later, and an account on a music server you can reach:
[Jellyfin](https://jellyfin.org) 10.9 or later, or a server that speaks the
[OpenSubsonic](https://opensubsonic.netlify.app) API, such as [Navidrome](https://www.navidrome.org).

## Enter the address

Type the address you open your server with in a browser, such as `music.example.com`. If the server lives under a
path or on a port of its own, add that too: `music.example.com/jellyfin` or `192.168.1.20:8097`.

On your home network, a name or number on its own is enough. For `192.168.1.20` or `nas.local`, Songbird also tries
the usual ports of Jellyfin (8096) and Navidrome (4533). The first time, iOS asks whether Songbird may use your local
network. Choose Allow, or it can't see a server at home.

### When you need HTTPS

Not at home. Anywhere else, yes: Songbird connects only with HTTPS there, so nobody on the way can read your password.
Private addresses such as `192.168.1.20`, names that end in `.local` and names without a dot count as home. Tailscale's
100.x addresses don't.

## Sign in

**With your password.** It goes to your own server and nowhere else.

**With Quick Connect,** on a Jellyfin server that has it turned on. Tap Use Quick Connect and Songbird shows a code.
In Jellyfin, on a device where you're already signed in, open your profile, then Quick Connect, and enter the code.
Songbird signs in by itself. It works the other way round too: to approve another device from Songbird, open your
account and choose Approve Another Device.

**With an API key,** on an OpenSubsonic server that takes them. Turn on Use API key and paste the key.

## Add a second address

Many servers have one address at home and another that works from anywhere. Give Songbird both, and it uses whichever
answers first. Tap your picture at the top of the screen, then your account, then Add Address.

More servers and more people go on the same page, under Add Account. Downloads and recent searches stay with the account
they belong to.

## Special cases

### A certificate you made yourself

Songbird shows you the certificate when you sign in and asks whether to trust it. Compare the fingerprint with your
server's first. If the certificate changes later, Songbird asks again.

### A server behind a sign-in page
{: #a-server-behind-a-sign-in-page}

Some servers sit behind a service such as Cloudflare Access, which turns apps away. For a Jellyfin server, tap Advanced
under the address and add the headers that service asks for, such as `CF-Access-Client-Id` and
`CF-Access-Client-Secret`. Songbird keeps them in the Keychain and sends them with every request to that server. You can
change them later under Custom Headers in your account. This doesn't work for Navidrome and other OpenSubsonic servers.

## If it doesn't connect
{: #if-it-doesnt-connect}

First open the address in Safari on the same device. If Safari can't open it either, the trouble is between your device
and the server. If Safari can, this is what Songbird's message means:

| Songbird says | What to do |
| --- | --- |
| Songbird can't use your home network | In iOS Settings, open Privacy & Security, then Local Network, and turn on Songbird. |
| There's no server with that name | Look for a typo. A name that only works at home doesn't work away from it. |
| The server didn't answer | Check that the server is running, and that your device is on the network it's on. |
| Couldn't connect with HTTPS | The server has no HTTPS at this address. Set it up there, or use its home address while you're at home. |
| That address answered, but it isn't a supported music server | Something else lives there. Check the port and the path. |
| This address answered, but not as a music server | A sign-in page may stand in front of it. See [A server behind a sign-in page](#a-server-behind-a-sign-in-page). |
| Songbird needs Jellyfin 10.9 or newer | Update the server. |
| This server doesn't take your password from Songbird | Your password may be checked somewhere else, such as LDAP. If the server offers API keys, sign in with one. |

Still stuck? [Support](../../support/) says how to get in touch.
