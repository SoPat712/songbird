import SongbirdModels

/// Fresh playlist summaries ordered by the listener's cached suggestions.
public enum PlaylistSuggestions {
    /// Keeps cached order, replaces stale metadata, drops deleted playlists and appends new ones.
    public static func ordered(_ playlists: [PlaylistSummary], cachedIDs: [String]) -> [PlaylistSummary] {
        var byID: [String: PlaylistSummary] = [:]
        for playlist in playlists { byID[playlist.id] = playlist }
        var seen: Set<String> = []
        return (cachedIDs + playlists.map(\.id)).compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return byID[id]
        }
    }
}
