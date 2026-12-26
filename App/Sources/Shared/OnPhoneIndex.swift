import Foundation
import SongbirdModels

/// A downloaded album or playlist, as the index needs it: which one, and the songs it was downloaded with.
struct OnPhoneCollection: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case album, playlist
    }

    let kind: Kind
    let id: String
    let songIDs: [String]
}

/// What of an account's library is on the phone: its downloaded songs and the complete songs kept from listening.
/// A page drawn from saved data asks it which tiles and rows can play (full color) and which only keep their cover,
/// greyed. An album or an artist counts once one of its songs is here; a playlist counts when it
/// was downloaded as a playlist and one of its songs is here, since a saved list of playlists doesn't say which
/// songs each holds.
struct OnPhoneIndex: Equatable, Sendable {
    private(set) var songIDs: Set<String> = []
    private var albumIDs: Set<String> = []
    private var artistIDs: Set<String> = []
    private var artistNames: Set<String> = []
    private var playlistIDs: Set<String> = []

    /// Nothing on the phone.
    init() {}

    /// `tracks` are the songs on the phone; `collections` the albums and playlists that were downloaded whole.
    init(tracks: [PlayableTrack], collections: [OnPhoneCollection] = []) {
        for track in tracks {
            songIDs.insert(track.id)
            if let albumID = track.albumId { albumIDs.insert(albumID) }
            if let artistID = track.artistId { artistIDs.insert(artistID) }
            artistNames.insert(Self.folded(track.artist))
        }
        for collection in collections {
            guard collection.songIDs.contains(where: { songIDs.contains($0) }) else { continue }
            switch collection.kind {
            case .album: albumIDs.insert(collection.id)
            case .playlist: playlistIDs.insert(collection.id)
            }
        }
    }

    var isEmpty: Bool { songIDs.isEmpty }

    func holds(song id: String) -> Bool { songIDs.contains(id) }

    func holds(album: AlbumSummary) -> Bool { albumIDs.contains(album.id) }

    /// By the artist's id, or by name where a song names its artist without one.
    func holds(artist: ArtistSummary) -> Bool {
        artistIDs.contains(artist.id) || artistNames.contains(Self.folded(artist.name))
    }

    func holds(playlistID: String?) -> Bool {
        guard let playlistID else { return false }
        return playlistIDs.contains(playlistID)
    }

    /// Whether any of these songs is on the phone: a mix's, say.
    func holds(anyOf songs: [String]) -> Bool {
        songs.contains { songIDs.contains($0) }
    }

    func holds(mix: Mix) -> Bool {
        mix.tracks.contains { songIDs.contains($0.id) }
    }

    func holds(_ item: JumpBackInItem) -> Bool {
        switch item {
        case .album(let album, _): holds(album: album)
        case .artist(let artist, _): holds(artist: artist)
        case .playlist(let playlist, _): holds(playlistID: playlist.id)
        }
    }

    /// The songs among `tracks` that are an artist's, by the rule that says whether the artist is on the phone.
    static func songs(by artist: ArtistSummary, in tracks: [PlayableTrack]) -> [PlayableTrack] {
        let name = folded(artist.name)
        return tracks.filter { $0.artistId == artist.id || folded($0.artist) == name }
    }

    /// The songs among `tracks` that play with no server, in their order.
    func playable(_ tracks: [PlayableTrack]) -> [PlayableTrack] {
        tracks.filter { songIDs.contains($0.id) }
    }

    /// The songs among `tracks` that play with no server, and where the one at `index` lands among them. Found by
    /// position, not by id, so a playlist holding a song twice starts at the copy that was tapped. Nil when none of
    /// them is here, or when the tapped one isn't: another song doesn't start in its place.
    func playable(_ tracks: [PlayableTrack], startingAt index: Int?) -> (tracks: [PlayableTrack], start: Int?)? {
        var here: [PlayableTrack] = []
        var start: Int?
        for (position, track) in tracks.enumerated() where songIDs.contains(track.id) {
            if position == index { start = here.count }
            here.append(track)
        }
        guard !here.isEmpty else { return nil }
        guard let index, tracks.indices.contains(index) else { return (here, nil) }
        guard let start else { return nil }
        return (here, start)
    }

    fileprivate static func folded(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
    }
}

/// The songs a list of what is on the phone shows already. One song can be stored twice, as a server may know it by
/// more than one id: its album's, a search result's. The copies look the same in a list, so one stands for them.
struct ListedSongs {
    private struct Name: Hashable {
        let title: String
        let artist: String
        let album: String
    }

    private struct Copy {
        let duration: TimeInterval
        let trackNumber: Int?
    }

    private var copies: [Name: [Copy]] = [:]

    /// `downloads`, which are all listed, then the songs of `kept` that aren't copies of a song before them.
    static func oneOfEach(downloads: [PlayableTrack], kept: [PlayableTrack]) -> [PlayableTrack] {
        var listed = ListedSongs()
        for track in downloads { _ = listed.add(track) }
        return downloads + kept.filter { listed.add($0) }
    }

    /// Notes a song; false when a copy of it was noted before. Two songs of the same name on one album differ in their
    /// length or their number, and a song of unknown length is never taken for a copy.
    mutating func add(_ track: PlayableTrack) -> Bool {
        guard let duration = track.duration, duration > 0 else { return true }
        let name = Name(
            title: OnPhoneIndex.folded(track.title), artist: OnPhoneIndex.folded(track.artist),
            album: OnPhoneIndex.folded(track.album ?? "")
        )
        let isCopy = copies[name, default: []].contains { other in
            guard abs(other.duration - duration) < 1.5 else { return false }
            guard let one = other.trackNumber, let two = track.trackNumber else { return true }
            return one == two
        }
        copies[name, default: []].append(Copy(duration: duration, trackNumber: track.trackNumber))
        return !isCopy
    }
}

/// Search with no server: it looks through the songs on the phone, and the albums and artists they belong to
/// (in Offline mode, Search showed "Couldn't load results").
enum OnPhoneSearch {
    /// What `query` finds among `tracks`. Every word of the query has to be in the name, whatever the case, the
    /// accents or the kind of apostrophe; for a song the words may be spread over its title, artist and album
    /// ("adele hello"). A name that begins with the query comes before one that only holds it; artists and albums whose own
    /// name matches come before the songs, as the thing most likely meant.
    static func results(for query: String, in tracks: [PlayableTrack], limit: Int = 40) -> SearchResults {
        let words = folded(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return SearchResults(top: nil, merged: []) }
        let whole = words.joined(separator: " ")
        /// 0 when the name begins with the query, 1 when it holds every word, nil when it doesn't.
        func rank(_ name: String?) -> Int? {
            guard let name else { return nil }
            return match(folded(name))
        }
        func match(_ plain: String) -> Int? {
            guard words.allSatisfy({ plain.contains($0) }) else { return nil }
            return plain.hasPrefix(whole) ? 0 : 1
        }

        var artists: [(rank: Int, hit: SearchHit)] = []
        var albums: [(rank: Int, hit: SearchHit)] = []
        var songs: [(rank: Int, hit: SearchHit)] = []
        var seenArtists: Set<String> = []
        var seenAlbums: Set<String> = []
        var seenSongs: Set<String> = []
        lazy var songsByAlbum = Dictionary(grouping: tracks) { $0.albumId ?? "" }
        for track in tracks {
            if let rank = rank(track.artist) {
                let key = track.artistId ?? folded(track.artist)
                if seenArtists.insert(key).inserted, let id = track.artistId {
                    artists.append((rank, .artist(ArtistSummary(id: id, name: track.artist))))
                }
            }
            if let albumID = track.albumId, let rank = rank(track.album), seenAlbums.insert(albumID).inserted {
                let album = AlbumSummary(
                    id: albumID, title: track.album ?? "",
                    artist: AlbumCredit.artist(of: songsByAlbum[albumID] ?? [track]), artworkURL: track.artworkURL
                )
                albums.append((rank, .album(album)))
            }
            // A song is found by its own title, by all its names together ("adele hello"), and last by its artist or
            // album alone.
            let byTitle = rank(track.title)
            let byOther = rank(track.artist) ?? rank(track.album)
            let found: Int? =
                if let byTitle {
                    byTitle
                } else if byOther != nil {
                    3
                } else if match(folded([track.title, track.artist, track.album ?? ""].joined(separator: " ")))
                    != nil
                {
                    2
                } else {
                    nil
                }
            if let found, seenSongs.insert(track.id).inserted {
                songs.append((found, .song(LibraryTrack(track: track))))
            }
        }
        func ordered(_ hits: [(rank: Int, hit: SearchHit)]) -> [SearchHit] {
            hits.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.hit)
        }
        // Names that begin with the query lead; then the songs; then the rest of the names.
        let named = ordered(artists) + ordered(albums)
        let merged = Array(
            (named.filter { leads($0, rank) } + ordered(songs) + named.filter { !leads($0, rank) }).prefix(limit)
        )
        return SearchResults(top: merged.first, merged: merged)
    }

    private static func leads(_ hit: SearchHit, _ rank: (String?) -> Int?) -> Bool {
        switch hit {
        case .artist(let artist): rank(artist.name) == 0
        case .album(let album): rank(album.title) == 0
        default: false
        }
    }

    private static func folded(_ text: String) -> String {
        // The keyboard types a curly apostrophe and tags hold either kind, or none.
        text.filter { $0 != "'" && $0 != "\u{2019}" && $0 != "\u{2018}" }
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
    }
}

extension JumpBackInItem {
    /// The page the tile opens: what a greyed tile still opens offline.
    var page: AnyHashable {
        switch self {
        case .album(let album, _): AnyHashable(album)
        case .playlist(let playlist, _): AnyHashable(playlist)
        case .artist(let artist, _): AnyHashable(artist)
        }
    }
}
