/// A nonsecret persisted copy of optional music features for offline account presentation.
struct MusicCapabilitySnapshot: Codable, Sendable {
    let recentPlays: Bool
    let jumpBackIn: Bool
    let albumLists: Bool
    let homeAlbums: Bool
    let mixes: Bool
    let lyrics: Bool
    let similarTracks: Bool
    let similarAlbums: Bool
    let playlistEditing: Bool
    let playlistPins: Bool
    let musicFolders: Bool

    init(_ value: MusicServerCapabilities) {
        recentPlays = value.recentPlays
        jumpBackIn = value.jumpBackIn
        albumLists = value.albumLists
        homeAlbums = value.homeAlbums
        mixes = value.mixes
        lyrics = value.lyrics
        similarTracks = value.similarTracks
        similarAlbums = value.similarAlbums
        playlistEditing = value.playlistEditing
        playlistPins = value.playlistPins
        musicFolders = value.musicFolders
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        recentPlays = try values.decode(Bool.self, forKey: .recentPlays)
        jumpBackIn = try values.decode(Bool.self, forKey: .jumpBackIn)
        // Missing from a copy saved before the app knew this feature.
        albumLists = try values.decodeIfPresent(Bool.self, forKey: .albumLists) ?? false
        // Older than this feature: a server that lists recent songs has always had what it takes.
        homeAlbums = try values.decodeIfPresent(Bool.self, forKey: .homeAlbums) ?? (albumLists || recentPlays)
        mixes = try values.decode(Bool.self, forKey: .mixes)
        lyrics = try values.decode(Bool.self, forKey: .lyrics)
        similarTracks = try values.decode(Bool.self, forKey: .similarTracks)
        similarAlbums = try values.decode(Bool.self, forKey: .similarAlbums)
        playlistEditing = try values.decode(Bool.self, forKey: .playlistEditing)
        playlistPins = try values.decode(Bool.self, forKey: .playlistPins)
        musicFolders = try values.decode(Bool.self, forKey: .musicFolders)
    }

    var capabilities: MusicServerCapabilities {
        MusicServerCapabilities(
            recentPlays: recentPlays, jumpBackIn: jumpBackIn, albumLists: albumLists, homeAlbums: homeAlbums,
            mixes: mixes,
            lyrics: lyrics,
            similarTracks: similarTracks, similarAlbums: similarAlbums, playlistEditing: playlistEditing,
            playlistPins: playlistPins, musicFolders: musicFolders
        )
    }

    static var jellyfin: MusicServerCapabilities {
        MusicServerCapabilities(
            recentPlays: true, jumpBackIn: true, mixes: true, lyrics: true, similarTracks: true,
            similarAlbums: true, playlistEditing: true, playlistPins: true, musicFolders: true
        )
    }
}
