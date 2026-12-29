import Foundation
import ServerKit
import SongbirdModels

/// Which songs an album's sources add up to. The page, its source menu and the check on a service's shorter album
/// all count with this, so they can't name different numbers for one album.
extension AllstarrAlbumTwins {
    /// The library's album with the songs it lacks joined in, in album order. The library's own song comes first
    /// where two share a place.
    func wholeAlbum(_ library: AlbumDetail) -> AlbumDetail {
        library.joined(by: songsMissing(from: library.tracks))
    }

    /// Every place the album is: the media server when it has it, then the services, each named once. One service
    /// reached two ways is one service to the listener.
    func places(library: AllstarrProvider?) -> [AllstarrProvider] {
        var seen: Set<String> = []
        return ([library] + serviceSources.map(\.provider)).compactMap(\.self).filter {
            seen.insert($0.name.lowercased()).inserted
        }
    }
}

extension AlbumDetail {
    /// The album with more of its songs, in album order.
    func joined(by missing: [LibraryTrack]) -> AlbumDetail {
        guard !missing.isEmpty else { return self }
        var whole = self
        let places =
            tracks.enumerated().map { (0, $0.offset, $0.element) }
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

    /// The songs allstarr joined into a library album's own list from the services. It does so only when they answer in
    /// time, so one read of an album can have them and the next not.
    var joinedSongs: [LibraryTrack] {
        summary.id.hasPrefix("ext-") ? [] : tracks.filter { $0.id.hasPrefix("ext-") }
    }

    /// A library album with only the media server's own songs.
    var libraryOnly: AlbumDetail {
        let joined = joinedSongs
        guard !joined.isEmpty else { return self }
        var own = self
        own.tracks = tracks.filter { !$0.id.hasPrefix("ext-") }
        own.songCount = own.tracks.count
        own.totalDuration -= joined.compactMap(\.track.duration).reduce(0, +)
        own.playCount -= joined.map(\.playCount).reduce(0, +)
        return own
    }

    /// The whole album's length, or nil while a song's is unknown: some services list their songs without one, and an
    /// album with 4 of its 16 songs in the library said "16 songs · 16 min".
    var knownDuration: TimeInterval? {
        tracks.contains { ($0.track.duration ?? 0) <= 0 } ? nil : totalDuration
    }
}

/// What the menu on an album's source line has to choose from.
enum AlbumSourceChoices {
    /// Whether the line is a menu: there is another source or version to open, or more of them to search for.
    static func offersChoices(_ twins: AllstarrAlbumTwins?, moreSearch: String?) -> Bool {
        if moreSearch != nil { return true }
        guard let twins else { return false }
        return !twins.serviceSources.isEmpty || twins.couldBe.contains { $0.pageID != nil }
    }

    /// What "Search for More" looks for, or nil where it isn't offered: only where the Search page would ask the
    /// services too, so not on a plain server, and not offline, where it looks through this iPhone alone.
    static func moreSearch(
        for album: AlbumSummary, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?, isOffline: Bool
    ) -> String? {
        guard !isOffline, let connection, let words = searchWords(for: album),
            AllstarrSearchStream(connection: connection).streamsServices(for: words, capabilities: capabilities)
        else { return nil }
        return words
    }

    /// The album's title with its artist, since many albums share a title. The server's ranking knows an artist typed
    /// beside a title: that artist's album comes first, before others of the same name.
    static func searchWords(for album: AlbumSummary) -> String? {
        guard let title = MediaTitleFormatting.knownAlbum(album.title)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        let artist = album.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let isUnnamed = MediaTitleFormatting.artist(artist) == MediaTitleFormatting.artist(nil)
        // An album named after its artist would only say the name twice.
        guard !isUnnamed, title.compare(artist, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        else { return title }
        let both = "\(title) \(artist)"
        // The server refuses a longer search.
        return both.utf16.count <= 200 ? both : title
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
        librarySongCount = library?.libraryOnly.tracks.count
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
