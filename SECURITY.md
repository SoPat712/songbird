# Security

## Reporting a vulnerability

Please don't open a public issue for a security problem. Email **songbird@joshpatra.me**, or use GitHub's
[private vulnerability reporting](https://github.com/SoPat712/songbird/security/advisories/new), with:

- what the problem is and what an attacker could do with it,
- the steps or a proof of concept to reproduce it,
- the Songbird version or commit, and the server type and version involved.

You'll get a reply within a few days. Once a fix is ready, the report is credited unless you'd rather stay
anonymous.

## Scope

Songbird is a client: it signs in to servers you choose and keeps your credentials in the Keychain. Problems in
how it stores credentials, trusts certificates, talks to servers, handles links or shares data with its widgets,
Watch app and extensions are in scope. Problems in Jellyfin, Navidrome or allstarr themselves belong to those
projects.

## Supported versions

Only the latest code on `main` is supported.
