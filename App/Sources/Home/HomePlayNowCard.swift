import Foundation
import PlaybackEngine
import SongbirdModels

/// A small card of Home's Play now row: a tap starts its music at once.
struct HomePlayNowCard: Identifiable, Hashable, Sendable {
    enum Music: Hashable, Sendable {
        /// One of the app's own mixes, on a server that keeps none for the listener.
        case mix(Mix)
        case allSongs
        case favorites
        case notHeardLately(HomePlayNow.NotHeard)
        case newest(albumIDs: [String])
    }

    /// What the line under the name says. Only what is known to be so.
    enum Detail: Hashable, Sendable {
        case songs(Int)
        case fromLibrary
        case addedThisMonth
        case albums(Int)
    }

    let music: Music
    var detail: Detail?
    var artworkURL: URL?
    /// Offline, the songs on this device that the card plays; nil while the server is asked for them.
    var songs: [PlayableTrack]?

    var id: String {
        switch music {
        case .mix(let mix): "mix-\(mix.id)"
        case .allSongs: "all-songs"
        case .favorites: "favorites"
        case .notHeardLately: "not-heard-lately"
        case .newest: "newest"
        }
    }

    var title: String {
        switch music {
        case .mix(let mix): mix.title
        case .allSongs: String(localized: "Shuffle all", comment: "Home card that shuffles the whole library.")
        case .favorites: String(localized: "Favorites")
        case .notHeardLately:
            String(localized: "Not heard lately", comment: "Home card that plays songs last played long ago.")
        case .newest: String(localized: "Newest", comment: "Home card that plays the albums added last.")
        }
    }

    var symbol: String {
        switch music {
        case .mix: "waveform"
        case .allSongs: "shuffle"
        case .favorites: "star.fill"
        case .notHeardLately: "moon.stars"
        case .newest: "sparkles"
        }
    }

    /// The name the queue goes by. The card is the one playing while the player's queue has it.
    var context: QueueContext {
        switch music {
        case .mix(let mix): QueueContext(kind: .mix, id: mix.id, title: mix.title)
        case .allSongs:
            QueueContext(
                kind: .songs, id: "home-all-songs",
                title: String(localized: "All songs", comment: "Name of the queue that shuffles the whole library."))
        // As the Favorites page names it: its shuffle is the same queue.
        case .favorites: QueueContext(kind: .songs, title: title)
        case .notHeardLately: QueueContext(kind: .songs, id: "home-not-heard-lately", title: title)
        case .newest: QueueContext(kind: .songs, id: "home-newest", title: title)
        }
    }

    /// The songs that came with the card. The others are read when it is tapped.
    var knownSongs: [PlayableTrack]? {
        switch music {
        case .mix(let mix): mix.tracks
        case .notHeardLately(let found): found.songs.isEmpty ? nil : found.songs
        case .allSongs, .favorites, .newest: nil
        }
    }

    /// Whether the card's songs are mixed. The songs not heard for longest and the newest albums keep their order,
    /// which is what the cards are about.
    var isShuffled: Bool {
        switch music {
        case .allSongs, .favorites: true
        case .mix, .notHeardLately, .newest: false
        }
    }
}

extension HomePlayNowCard {
    /// The row's cards, each only with something behind it: the app's own mixes, then the four that every server can
    /// fill.
    static func cards(
        mixes: [Mix], playNow: HomePlayNow?, albums: HomeAlbums, now: Date, calendar: Calendar = .current
    ) -> [HomePlayNowCard] {
        var cards = mixes.filter { !$0.tracks.isEmpty }.map { mix in
            HomePlayNowCard(music: .mix(mix), detail: .songs(mix.tracks.count), artworkURL: cover(of: mix))
        }
        // Without a count there are songs all the same where there are albums.
        if playNow?.songTotal.map({ $0 > 0 }) ?? !albums.recentlyAdded.isEmpty {
            cards.append(
                HomePlayNowCard(
                    music: .allSongs, detail: playNow?.songTotal.map(Detail.songs), artworkURL: allSongsCover(albums)))
        }
        if let favorites = playNow?.favorites {
            cards.append(
                HomePlayNowCard(
                    music: .favorites, detail: .songs(favorites.count), artworkURL: favorites.artworkURL))
        }
        if let notHeard = playNow?.notHeardLately, !notHeard.songs.isEmpty || !notHeard.albumIDs.isEmpty {
            cards.append(
                HomePlayNowCard(
                    music: .notHeardLately(notHeard), detail: .fromLibrary, artworkURL: notHeard.artworkURL))
        }
        if !albums.recentlyAdded.isEmpty {
            cards.append(newest(albums.recentlyAdded, now: now, calendar: calendar))
        }
        return cards
    }

    /// The cards that play with no server, each with the songs of it that are on this device.
    static func cardsOnPhone(
        mixes: [Mix], playNow: HomePlayNow?, albums: HomeAlbums, favorites: [PlayableTrack],
        tracks: [PlayableTrack], listed: [PlayableTrack], index: OnPhoneIndex
    ) -> [HomePlayNowCard] {
        func songs(ofAlbums ids: [String]) -> [PlayableTrack] {
            let byAlbum = Dictionary(grouping: tracks) { $0.albumId ?? "" }
            return ids.flatMap { id in
                (byAlbum[id] ?? []).sorted {
                    ($0.discNumber ?? 1, $0.trackNumber ?? .max) < ($1.discNumber ?? 1, $1.trackNumber ?? .max)
                }
            }
        }
        func card(_ music: Music, _ songs: [PlayableTrack], artworkURL: URL? = nil) -> HomePlayNowCard? {
            guard let first = songs.first else { return nil }
            return HomePlayNowCard(
                music: music, detail: .songs(songs.count), artworkURL: artworkURL ?? first.artworkURL, songs: songs)
        }
        var cards = mixes.map { card(.mix($0), index.playable($0.tracks), artworkURL: cover(of: $0)) }
        cards.append(card(.allSongs, listed))
        cards.append(card(.favorites, index.playable(favorites)))
        if let notHeard = playNow?.notHeardLately {
            // None of an album's songs was played since the album was.
            let here = index.playable(notHeard.songs) + songs(ofAlbums: notHeard.albumIDs)
            cards.append(card(.notHeardLately(notHeard), here))
        }
        let newest = albums.recentlyAdded.map(\.id)
        cards.append(card(.newest(albumIDs: newest), songs(ofAlbums: newest)))
        return cards.compactMap { $0 }
    }

    private static func newest(_ albums: [AlbumSummary], now: Date, calendar: Calendar) -> HomePlayNowCard {
        let areFromThisMonth = albums.allSatisfy { album in
            album.dateAdded.map { calendar.isDate($0, equalTo: now, toGranularity: .month) } ?? false
        }
        return HomePlayNowCard(
            music: .newest(albumIDs: albums.map(\.id)),
            detail: areFromThisMonth ? .addedThisMonth : .albums(albums.count),
            artworkURL: albums.lazy.compactMap(\.artworkURL).first)
    }

    private static func cover(of mix: Mix) -> URL? {
        mix.tracks.lazy.compactMap(\.artworkURL).first ?? mix.coverURLs.first
    }

    /// Another cover than Newest has beside it.
    private static func allSongsCover(_ albums: HomeAlbums) -> URL? {
        albums.mostPlayed.lazy.compactMap(\.artworkURL).first
            ?? albums.recentlyAdded.lazy.compactMap(\.artworkURL).reversed().first
    }
}
