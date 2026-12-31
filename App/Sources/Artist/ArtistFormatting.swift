import Foundation
import SongbirdModels

enum ArtistFormatting {
    static func counts(_ artist: ArtistSummary) -> String {
        [
            artist.albumCount.map(AlbumFormatting.albumCount),
            // A server that counts an artist's albums but not their songs sends 0, and the row said "1 album ·
            // 0 songs"; a zero count is left out.
            artist.songCount.flatMap { $0 > 0 ? $0 : nil }.map { count in
                CachedFormatting.count(count, noun: "song") {
                    String(AttributedString(localized: "^[\($0) song](inflect: true)").characters)
                }
            },
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    /// - Parameter shownAlbums: What the page lists under Albums once allstarr's page is complete. The server's own
    ///   count has the singles and the releases of others in it, which stand on shelves of their own.
    /// - Parameter showsPlays: False when allstarr counts the plays: it has no total for an artist, and the media
    ///   server's leaves out imported listens, so it said less than one of the artist's own songs.
    static func subtitle(
        summary: ArtistSummary, detail: ArtistDetail?, shownAlbums: Int? = nil, showsPlays: Bool
    ) -> String {
        var parts: [String] = []
        if let genre = MediaTitleFormatting.shownGenre(detail?.genres.first) { parts.append(genre) }
        let count = shownAlbums ?? detail?.summary.albumCount ?? summary.albumCount ?? detail?.albums.count
        if let count, shownAlbums == nil || count > 0 {
            parts.append(AlbumFormatting.albumCount(count))
        }
        if showsPlays, let playCount = detail?.playCount, playCount > 0 {
            parts.append(String(localized: "you've played them \(playCount.formatted())×"))
        }
        return parts.joined(separator: " · ")
    }

    /// Up to four different covers from the front of the artist's albums, to stand in for a missing photo.
    static func photoCovers(of albums: [AlbumSummary]) -> [URL] {
        var seen: Set<URL> = []
        return Array(albums.compactMap(\.artworkURL).filter { seen.insert($0).inserted }.prefix(4))
    }

    /// The day alone for a release of this year. An older one says its year too: "JUL 5" over an album from the
    /// nineties read as if it came out last summer.
    static func releaseHeading(
        _ album: AlbumSummary, detail: AlbumDetail?, locale: Locale, now: Date = .now
    ) -> String {
        let date: String?
        if let releaseDate = detail?.releaseDate {
            // Release dates are days kept as midnight UTC.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let isThisYear = calendar.isDate(releaseDate, equalTo: now, toGranularity: .year)
            date = CachedFormatting.string(
                from: releaseDate, template: isThisYear ? "MMM d" : "yMMMd", locale: locale, timeZone: .gmt
            ).uppercased(with: locale)
        } else {
            date = album.year.map { $0.formatted(.number.grouping(.never)) }
        }
        return [String(localized: "LATEST RELEASE", comment: "Heading for an artist's latest album."), date].compactMap
        { $0 }.joined(separator: " · ")
    }

    static func albumLine(for song: LibraryTrack, detail: ArtistDetail) -> String? {
        guard let album = detail.albums.first(where: { $0.id == song.track.albumId }) else {
            return song.track.album.map { MediaTitleFormatting.album($0) }
        }
        let title = MediaTitleFormatting.album(album.title)
        if album.id == detail.latestRelease?.id { return title }
        return [title, album.year.map { $0.formatted(.number.grouping(.never)) }].compactMap { $0 }.joined(
            separator: " · ")
    }
}
