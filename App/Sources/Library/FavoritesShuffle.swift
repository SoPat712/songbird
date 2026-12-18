import Foundation
import SongbirdModels

enum FavoritesShuffle {
    /// The most songs one shuffle gathers; beyond it the first ones stand for the list.
    static let limit = 5_000

    /// The songs already on the page followed by the rest of the list, fetched a page at a time from where the page
    /// stopped. A page that fails or comes back empty ends the fetch with what there is.
    @MainActor
    static func tracks(
        loaded: [PlayableTrack], nextStartIndex: Int, total: Int,
        page: (Int) async throws -> [PlayableTrack]
    ) async -> [PlayableTrack] {
        var tracks = loaded
        var seen = Set(loaded.map(\.id))
        var offset = nextStartIndex
        while offset < total, tracks.count < limit, !Task.isCancelled {
            guard let more = try? await page(offset), !more.isEmpty else { break }
            tracks += more.filter { seen.insert($0.id).inserted }
            offset += more.count
        }
        return Array(tracks.prefix(limit))
    }
}

/// The orders the Favorites page offers. The phone does the ordering. On allstarr the favorites are two
/// lists joined, library songs from Jellyfin and streamed ones from its own store, and the page reads the whole
/// list and puts it in order here.
///
/// "Recently favorited" needs the day each star was set. A Subsonic server keeps it (`starred`), and allstarr sends
/// it for a star set through it (`AllstarrFavoritedAt`); a plain Jellyfin server keeps none, and there the order
/// isn't offered (`choices`).
enum FavoritesSort: String, CaseIterable, Sendable {
    case title, artist, album, recent

    var title: String {
        switch self {
        case .title: String(localized: "Title", comment: "Library sort order.")
        case .artist: String(localized: "Artist", comment: "Library sort order.")
        case .album: String(localized: "Album", comment: "Library sort order.")
        case .recent: String(localized: "Recently favorited", comment: "Library sort order.")
        }
    }

    /// The orders this list can be put in: "Recently favorited" only where one of its songs says when it was
    /// favorited.
    static func choices<Item>(for items: [Item], song: (Item) -> LibraryTrack?) -> [FavoritesSort] {
        items.contains { song($0)?.favoritedAt != nil } ? allCases : allCases.filter { $0 != .recent }
    }

    /// This order where the list can be put in it, else by title: the remembered choice stays as it is, so it
    /// comes back with a list that has the dates.
    func resolved(among choices: [FavoritesSort]) -> FavoritesSort {
        choices.contains(self) ? self : .title
    }

    /// `items` in this order. An item with no song (an album or an artist among the favorites) keeps its place
    /// after the songs; songs that tie keep the order they came in.
    func ordered<Item>(_ items: [Item], song: (Item) -> LibraryTrack?) -> [Item] {
        let keyed = items.enumerated().map { (place: $0.offset, item: $0.element, song: song($0.element)) }
        return keyed.sorted { lhs, rhs in
            guard let first = lhs.song, let second = rhs.song else {
                if (lhs.song == nil) != (rhs.song == nil) { return lhs.song != nil }
                return lhs.place < rhs.place
            }
            return comesFirst(first, second) ?? (lhs.place < rhs.place)
        }
        .map { $0.item }
    }

    /// Whether `first` stands before `second`, or nil when this order doesn't tell them apart.
    private func comesFirst(_ first: LibraryTrack, _ second: LibraryTrack) -> Bool? {
        switch self {
        case .title:
            return Self.text(first.track.title, second.track.title)
                ?? Self.text(first.track.artist, second.track.artist)
        case .artist:
            return Self.text(first.track.artist, second.track.artist) ?? Self.inAlbum(first.track, second.track)
        case .album:
            return Self.inAlbum(first.track, second.track) ?? Self.text(first.track.artist, second.track.artist)
        case .recent:
            // The newest star first. A star with no date was set before the server kept dates (or, on allstarr,
            // straight in Jellyfin), so it counts as older than every star that has one; those go after, by the
            // day the file joined the library, then the ones with no date at all.
            if let byStar = Self.newer(first.favoritedAt, second.favoritedAt) { return byStar }
            if first.favoritedAt == nil, let byFile = Self.newer(first.dateAdded, second.dateAdded) { return byFile }
            return Self.text(first.track.title, second.track.title)
        }
    }

    /// The later of two dates first, and a date before none; nil when they don't differ.
    private static func newer(_ first: Date?, _ second: Date?) -> Bool? {
        switch (first, second) {
        case (let first?, let second?): first == second ? nil : first > second
        case (.some, nil): true
        case (nil, .some): false
        case (nil, nil): nil
        }
    }

    /// By album, then by place in it, then by title. A song with no album named stands after those with one.
    private static func inAlbum(_ first: PlayableTrack, _ second: PlayableTrack) -> Bool? {
        let albums = (first.album ?? "", second.album ?? "")
        if albums.0.isEmpty != albums.1.isEmpty { return !albums.0.isEmpty }
        if let byAlbum = text(albums.0, albums.1) { return byAlbum }
        let places = (
            (first.discNumber ?? 1, first.trackNumber ?? .max), (second.discNumber ?? 1, second.trackNumber ?? .max)
        )
        if places.0 != places.1 { return places.0 < places.1 }
        return text(first.title, second.title)
    }

    /// The way the Library's own lists compare names: without case, "Song 2" before "Song 10".
    private static func text(_ first: String, _ second: String) -> Bool? {
        let order = first.localizedStandardCompare(second)
        return order == .orderedSame ? nil : order == .orderedAscending
    }
}
