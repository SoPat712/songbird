/// A nonsecret persisted copy of optional music features for offline account presentation.
struct MusicCapabilitySnapshot: Codable, Sendable {
    let recentPlays: Bool
    let jumpBackIn: Bool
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
        mixes = value.mixes
        lyrics = value.lyrics
        similarTracks = value.similarTracks
        similarAlbums = value.similarAlbums
        playlistEditing = value.playlistEditing
        playlistPins = value.playlistPins
        musicFolders = value.musicFolders
    }

    var capabilities: MusicServerCapabilities {
        MusicServerCapabilities(
            recentPlays: recentPlays, jumpBackIn: jumpBackIn, mixes: mixes, lyrics: lyrics,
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
