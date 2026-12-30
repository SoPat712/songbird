import DesignSystem
import Foundation
import SongbirdModels

struct SearchRecent: Codable, Hashable, Identifiable {
    enum Kind: String, Codable {
        case query, song, album, artist, playlist
    }

    let kind: Kind
    let id: String
    let title: String
    let subtitle: String
    let artworkURL: URL?
    // Keep history metadata independent of translated display text.
    private let storedArtist: String?
    private let storedSongCount: Int?
    // Where a song is from: its menu's Go to Artist and Go to Album, and what a queue shows of it.
    private var storedArtistID: String?
    private var storedArtists: [TrackArtist]?
    private var storedAlbum: String?
    private var storedAlbumID: String?
    private var storedDuration: TimeInterval?

    /// A song saved before its artist and album were kept with it.
    var lacksPlace: Bool {
        kind == .song && storedArtistID == nil && storedAlbumID == nil && storedDuration == nil
    }

    var identity: String { "\(kind.rawValue)-\(id)" }
    var cornerRadius: CGFloat { kind == .artist ? 20 : SongbirdRadius.coverRow }
    /// What stands in for the entry's cover when it has none.
    var placeholder: ArtworkPlaceholder {
        switch kind {
        case .album: .album
        case .artist: .person
        case .query, .song, .playlist: .music
        }
    }

    init(query: String) {
        kind = .query
        id = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        title = query
        subtitle = String(localized: "Search", comment: "Recent search entry.")
        artworkURL = nil
        storedArtist = nil
        storedSongCount = nil
    }

    init(hit: SearchHit) {
        title = hit.searchTitle
        subtitle = hit.searchSubtitle
        artworkURL = hit.searchArtworkURL
        switch hit {
        case .song(let song): storedArtist = song.track.artist
        case .album(let album): storedArtist = album.artist
        case .artist, .playlist: storedArtist = nil
        }
        if case .playlist(let playlist) = hit { storedSongCount = playlist.songCount } else { storedSongCount = nil }
        switch hit {
        case .song(let song):
            kind = .song
            id = song.id
        case .album(let album):
            kind = .album
            id = album.id
        case .artist(let artist):
            kind = .artist
            id = artist.id
        case .playlist(let playlist):
            kind = .playlist
            id = playlist.id
        }
        if case .song(let song) = hit { keepPlace(of: song.track) }
    }

    /// The entry with the artist and album of its song, as the server has them now.
    func placed(by track: PlayableTrack) -> SearchRecent {
        var entry = self
        entry.keepPlace(of: track)
        return entry
    }

    private mutating func keepPlace(of track: PlayableTrack) {
        storedArtistID = track.artistId
        storedArtists = track.artists
        storedAlbum = track.album
        storedAlbumID = track.albumId
        storedDuration = track.duration
    }

    var hit: SearchHit? {
        switch kind {
        case .query: nil
        case .song:
            .song(
                LibraryTrack(
                    track: PlayableTrack(
                        id: id, title: title, artist: artist, artistId: storedArtistID, artists: storedArtists,
                        album: storedAlbum,
                        albumId: storedAlbumID, duration: storedDuration, artworkURL: artworkURL)))
        case .album:
            .album(AlbumSummary(id: id, title: title, artist: artist, artworkURL: artworkURL))
        case .artist:
            .artist(ArtistSummary(id: id, name: title, artworkURL: artworkURL))
        case .playlist:
            .playlist(
                PlaylistSummary(id: id, name: title, songCount: playlistSongCount, duration: 0, artworkURL: artworkURL))
        }
    }

    var displayTitle: String { hit?.displaySearchTitle ?? title }

    var displaySubtitle: String {
        if kind == .query { return String(localized: "Search") }
        return hit?.displaySearchSubtitle ?? subtitle
    }

    private var artist: String {
        storedArtist ?? subtitle.components(separatedBy: " · ").dropFirst().joined(separator: " · ")
    }

    private var playlistSongCount: Int {
        storedSongCount ?? Int(artist.split(separator: " ").first.map(String.init) ?? "") ?? 0
    }

    static func decode(_ json: String) -> [SearchRecent] {
        guard let data = json.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([SearchRecent].self, from: data)
        else { return [] }
        var seen: Set<String> = []
        return Array(decoded.filter { seen.insert($0.identity).inserted }.prefix(10))
    }

    static func encode(_ entries: [SearchRecent]) -> String {
        guard let data = try? JSONEncoder().encode(Array(entries.prefix(10))) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension SearchHit {
    var displaySearchTitle: String {
        switch self {
        case .song(let song): MediaTitleFormatting.song(song.track.title)
        case .album(let album): MediaTitleFormatting.album(album.title)
        case .artist(let artist): MediaTitleFormatting.artist(artist.name)
        case .playlist(let playlist): playlist.name
        }
    }

    var displaySearchSubtitle: String {
        switch self {
        case .song(let song): String(localized: "Song · \(MediaTitleFormatting.artist(song.track.artist))")
        case .album(let album): String(localized: "Album · \(MediaTitleFormatting.artist(album.artist))")
        case .artist, .playlist: searchSubtitle
        }
    }

    /// Whose song or album it is, as the pages write the name; nil for artists and playlists.
    var searchArtistName: String? {
        switch self {
        case .song(let song): MediaTitleFormatting.artist(song.track.artist)
        case .album(let album): MediaTitleFormatting.artist(album.artist)
        case .artist, .playlist: nil
        }
    }

    var searchTitle: String {
        switch self {
        case .song(let song): song.track.title
        case .album(let album): album.title
        case .artist(let artist): artist.name
        case .playlist(let playlist): playlist.name
        }
    }

    var searchSubtitle: String {
        switch self {
        case .song(let song): String(localized: "Song · \(song.track.artist)")
        case .album(let album): String(localized: "Album · \(album.artist)")
        case .artist: String(localized: "Artist")
        case .playlist(let playlist):
            String(AttributedString(localized: "Playlist · ^[\(playlist.songCount) song](inflect: true)").characters)
        }
    }

    var searchArtworkURL: URL? {
        switch self {
        case .song(let song): song.track.artworkURL
        case .album(let album): album.artworkURL
        case .artist(let artist): artist.artworkURL
        case .playlist(let playlist): playlist.artworkURL
        }
    }

    var searchIsArtist: Bool {
        if case .artist = self { return true }
        return false
    }

    /// What stands in for the hit's cover when it has none.
    var searchPlaceholder: ArtworkPlaceholder {
        switch self {
        case .album: .album
        case .artist: .person
        case .song, .playlist: .music
        }
    }
}
