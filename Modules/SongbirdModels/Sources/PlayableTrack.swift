import Foundation

/// One song as the player needs it.
public struct PlayableTrack: Identifiable, Hashable, Sendable, Codable {
    /// The server's item id. It changes only when a streaming song becomes a library item.
    public var id: String
    public var title: String
    public var artist: String
    /// The main artist's id, for "Go to Artist".
    public var artistId: String?
    /// Every artist of a song by several, in the server's order. Nil for a song by one, and in what older builds saved.
    public var artists: [TrackArtist]?
    public var album: String?
    public var albumId: String?
    public var discNumber: Int?
    public var trackNumber: Int?
    public var duration: TimeInterval?
    public var artworkURL: URL?
    /// Loudness correction in dB for this song (Jellyfin `NormalizationGain` on the song).
    public var trackGain: Float?
    /// Loudness correction in dB for its album (Jellyfin `NormalizationGain` on the album).
    public var albumGain: Float?
    /// The song's loudest sample, 1 being full scale, when the server knows it.
    public var trackPeak: Float?
    /// The loudest sample of its album.
    public var albumPeak: Float?
    /// The file's container as the server reports it ("flac", "m4a", "mp3", …).
    public var container: String?
    /// The file's bitrate in bits per second, when known.
    public var bitrate: Int?

    public init(
        id: String,
        title: String,
        artist: String,
        artistId: String? = nil,
        artists: [TrackArtist]? = nil,
        album: String? = nil,
        albumId: String? = nil,
        discNumber: Int? = nil,
        trackNumber: Int? = nil,
        duration: TimeInterval? = nil,
        artworkURL: URL? = nil,
        trackGain: Float? = nil,
        albumGain: Float? = nil,
        trackPeak: Float? = nil,
        albumPeak: Float? = nil,
        container: String? = nil,
        bitrate: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artistId = artistId
        self.artists = artists
        self.album = album
        self.albumId = albumId
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.duration = duration
        self.artworkURL = artworkURL
        self.trackGain = trackGain
        self.albumGain = albumGain
        self.trackPeak = trackPeak
        self.albumPeak = albumPeak
        self.container = container
        self.bitrate = bitrate
    }

    /// Whether both songs are on one album. An album can be put together from the library and a service, and each song
    /// keeps the id of the place it comes from: such songs belong together by the album's name and an artist in common.
    /// Two albums of a library are always two, whatever they are called.
    public func isOnSameAlbum(as other: PlayableTrack) -> Bool {
        if let albumId, let otherID = other.albumId {
            if albumId == otherID { return true }
            guard Self.isStreamedAlbum(albumId) || Self.isStreamedAlbum(otherID) else { return false }
        }
        guard let album, let otherAlbum = other.album, !album.isEmpty, Self.isSameName(album, otherAlbum) else {
            return false
        }
        return isCredited(other.mainArtist) || other.isCredited(mainArtist)
    }

    /// The song with every one of `credits` in its artist line. A list's answer can name fewer artists than the song's
    /// own does.
    public func crediting(_ credits: [TrackArtist]) -> PlayableTrack {
        let credits = credits.filter { !$0.name.isEmpty }
        guard credits.count > 1 else { return self }
        var song = self
        song.artist = TrackArtist.line(artist, naming: credits.map(\.name))
        if let several = TrackArtist.several(credits.map { ($0.id, $0.name) }), several.count > artists?.count ?? 0 {
            song.artists = several
        }
        return song
    }

    private var mainArtist: String { artists?.first?.name ?? artist }

    private func isCredited(_ name: String) -> Bool {
        guard !name.isEmpty else { return artist.isEmpty }
        return artist.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            || artists?.contains { Self.isSameName($0.name, name) } == true
    }

    private static func isStreamedAlbum(_ id: String) -> Bool { id.hasPrefix("ext-") || id.hasPrefix("alb_") }

    private static func isSameName(_ first: String, _ second: String) -> Bool {
        first.compare(second, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }
}

/// One of a song's artists, with the id their page opens by.
public struct TrackArtist: Hashable, Sendable, Codable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// "Juno Reyes & Ada Mirren", "A, B & C".
    public static func line(_ names: [String]) -> String? {
        let names = names.filter { !$0.isEmpty }
        guard names.count > 1, let last = names.last else { return names.first }
        return names.dropLast().joined(separator: ", ") + " & " + last
    }

    /// `line` as it is when it already names all of several artists, else one that does.
    public static func line(_ line: String, naming names: [String]) -> String {
        guard names.count > 1, !names.allSatisfy({ isNamed($0, in: line) }) else { return line }
        var seen: Set<String> = []
        return Self.line(names.filter { seen.insert(spaced($0)).inserted }) ?? line
    }

    /// Whole words only: Ye isn't named by "Kanye West".
    private static func isNamed(_ name: String, in line: String) -> Bool {
        let words = spaced(name)
        guard words.contains(where: { $0 != " " }) else { return line.contains(name) }
        return spaced(line).contains(words)
    }

    /// " jay z kanye west " for "JAY-Z & Kanye West".
    private static func spaced(_ text: String) -> String {
        let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return " " + plain.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
    }

    /// The artists a song's menu offers one by one; nil when there are fewer than two whose page can be opened.
    /// allstarr's own reference (`art_…`) opens none, so a credit that has only that is left out.
    public static func several(_ credits: [(id: String?, name: String?)]) -> [TrackArtist]? {
        var seen: Set<String> = []
        let artists = credits.compactMap { credit -> TrackArtist? in
            guard let id = credit.id, let name = credit.name, !id.isEmpty, !name.isEmpty, !id.hasPrefix("art_"),
                seen.insert(id).inserted
            else { return nil }
            return TrackArtist(id: id, name: name)
        }
        return artists.count > 1 ? artists : nil
    }
}
