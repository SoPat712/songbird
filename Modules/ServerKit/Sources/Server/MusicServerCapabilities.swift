/// Optional music features offered by a server, independently of Allstarr's service capabilities.
public struct MusicServerCapabilities: Hashable, Sendable {
    /// The server can supply recently played songs.
    public var recentPlays: Bool
    /// The server can supply recently played albums, playlists and artists.
    public var jumpBackIn: Bool
    /// The server keeps lists of its newest and most played albums, which stand in for the listening shelves it lacks.
    public var albumLists: Bool
    /// The newest albums and the most played ones can be found for Home, from the server's own lists or, without
    /// such lists, from its songs.
    public var homeAlbums: Bool
    /// The server can supply generated listening mixes.
    public var mixes: Bool
    /// The server can supply song lyrics.
    public var lyrics: Bool
    /// The server can recommend similar songs.
    public var similarTracks: Bool
    /// The server can recommend similar albums.
    public var similarAlbums: Bool
    /// The server supports playlist writes; individual playlists still determine edit permission.
    public var playlistEditing: Bool
    /// The server can retain the listener's ordered playlist pins.
    public var playlistPins: Bool
    /// The server exposes selectable music libraries or music folders.
    public var musicFolders: Bool

    /// Creates a capability snapshot; unsupported optional features default to false.
    public init(
        recentPlays: Bool = false, jumpBackIn: Bool = false, albumLists: Bool = false, homeAlbums: Bool = false,
        mixes: Bool = false, lyrics: Bool = false, similarTracks: Bool = false, similarAlbums: Bool = false,
        playlistEditing: Bool = false, playlistPins: Bool = false, musicFolders: Bool = false
    ) {
        self.recentPlays = recentPlays
        self.jumpBackIn = jumpBackIn
        self.albumLists = albumLists
        self.homeAlbums = homeAlbums
        self.mixes = mixes
        self.lyrics = lyrics
        self.similarTracks = similarTracks
        self.similarAlbums = similarAlbums
        self.playlistEditing = playlistEditing
        self.playlistPins = playlistPins
        self.musicFolders = musicFolders
    }
}

extension MusicServerCapabilities {
    /// What every Jellyfin can do, known without asking it.
    public static let jellyfin = MusicServerCapabilities(
        recentPlays: true, jumpBackIn: true, homeAlbums: true, mixes: true, lyrics: true, similarTracks: true,
        similarAlbums: true, playlistEditing: true, playlistPins: true, musicFolders: true
    )
}
