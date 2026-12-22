import Foundation
import ServerKit
import SongbirdModels

/// Which songs an album's sources add up to. The page, its source menu and the check on a service's shorter album
/// all count with this, so they can't name different numbers for one album.
extension AllstarrAlbumTwins {
    /// The proven service album's songs that aren't among the library's `own`.
    func songsMissing(from own: [LibraryTrack]) -> [LibraryTrack] {
        guard serviceAlbum != nil, !missingSongs.isEmpty else { return [] }
        let ids = Set(own.map(\.id))
        return missingSongs.filter { !ids.contains($0.id) }
    }

    /// The library's album with the songs it lacks joined in, in album order. The library's own song comes first
    /// where two share a place.
    func wholeAlbum(_ library: AlbumDetail) -> AlbumDetail {
        let missing = songsMissing(from: library.tracks)
        guard !missing.isEmpty else { return library }
        var whole = library
        let places =
            library.tracks.enumerated().map { (0, $0.offset, $0.element) }
            + missing.enumerated().map { (1, $0.offset, $0.element) }
        whole.tracks = places.sorted { first, second in
            let a = (first.2.track.discNumber ?? 1, first.2.track.trackNumber ?? Int.max, first.0, first.1)
            let b = (second.2.track.discNumber ?? 1, second.2.track.trackNumber ?? Int.max, second.0, second.1)
            return a < b
        }.map(\.2)
        whole.songCount = whole.tracks.count
        whole.totalDuration += missing.compactMap(\.track.duration).reduce(0, +)
        return whole
    }
}

/// Where a service's album page came from: the library album, its sources and how many songs each of its lists has.
struct AlbumSourceOrigin {
    /// The account whose library album this is. A service's album has the same id on every account.
    let accountID: UUID?
    let summary: AlbumSummary
    let twins: AllstarrAlbumTwins
    /// The library's own songs, and those with the service's songs joined in. Nil when the library's album hadn't
    /// loaded.
    let librarySongCount: Int?
    let wholeSongCount: Int?

    init(accountID: UUID?, summary: AlbumSummary, library: AlbumDetail?, twins: AllstarrAlbumTwins) {
        self.accountID = accountID
        self.summary = summary
        self.twins = twins
        librarySongCount = library?.tracks.count
        wholeSongCount = library.map { $0.tracks.count + twins.songsMissing(from: $0.tracks).count }
    }

    /// For a service's album opened by itself, as from search: the library album it is, nil when it isn't one.
    init?(accountID: UUID?, artist: String, twins: AllstarrAlbumTwins) {
        guard let album = twins.libraryAlbum, let id = album.pageID else { return nil }
        self.accountID = accountID
        self.twins = twins
        summary = AlbumSummary(
            id: id, title: album.title, artist: artist, year: album.year, artworkURL: album.artworkURL,
            songCount: album.songCount)
        librarySongCount = album.songCount
        // Every service listed has all of the library's songs, so the first that answers is the whole album.
        let service = twins.serviceSources.first { $0.isAvailable && $0.songCount != nil }?.songCount
        wholeSongCount = [album.songCount, service].compactMap(\.self).max()
    }
}
