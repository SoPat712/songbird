# SubsonicAPI

The Subsonic and OpenSubsonic client, copied from SwiftSonic (https://github.com/MathieuDubart/SwiftSonic, commit ab64756,
2026-10-22) under its MIT license (LICENSE here). Copied rather than added as a package so Songbird has no third-party
package dependencies. It only contacts the server it is given; its metrics hook reports to a collector the
caller passes. Local changes are noted in commit messages.
