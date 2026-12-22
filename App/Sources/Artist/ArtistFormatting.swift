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

    /// - Parameter showsPlays: False when allstarr counts the plays: it has no total for an artist, and the media
    ///   server's leaves out imported listens, so it said less than one of the artist's own songs.
    static func subtitle(summary: ArtistSummary, detail: ArtistDetail?, showsPlays: Bool) -> String {
        var parts: [String] = []
        if let genre = detail?.genres.first, !genre.isEmpty { parts.append(genre) }
        if let count = detail?.summary.albumCount ?? summary.albumCount ?? detail?.albums.count {
            parts.append(AlbumFormatting.albumCount(count))
        }
        if showsPlays, let playCount = detail?.playCount, playCount > 0 {
            parts.append(String(localized: "you've played them \(playCount.formatted())×"))
        }
        return parts.joined(separator: " · ")
    }

    static func releaseHeading(_ album: AlbumSummary, detail: AlbumDetail?, locale: Locale) -> String {
        let date: String?
        if let releaseDate = detail?.releaseDate {
            date = CachedFormatting.string(from: releaseDate, template: "MMM d", locale: locale).uppercased(
                with: locale)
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
