# Security

## Reporting a vulnerability

Please don't open a public issue for a security problem! Email **songbird@joshpatra.me**, or use GitHub's
[private vulnerability reporting](https://github.com/SoPat712/songbird/security/advisories/new), and include:

- what the problem is and what someone could do with it,
- the steps or a proof of concept to reproduce it,
- the Songbird version or commit, and the server type and version.

I'll get back to you within a few days. Once there's a fix, you'll get credit for the report, unless you'd rather stay
anonymous.

## Scope

Songbird is a client: it signs in to servers you choose and keeps your credentials in the Keychain. Problems with how
it stores credentials, trusts certificates, talks to servers, handles links, or shares data with its widgets, Watch app
and extensions are in scope. Problems in Jellyfin, Navidrome or allstarr themselves belong to those projects.

Also, please don't expose your music server straight to the internet if you can help it. My recommendation is
Tailscale or something like it!

## Supported versions

Only the latest release, and the latest code on `main`, get security fixes.
