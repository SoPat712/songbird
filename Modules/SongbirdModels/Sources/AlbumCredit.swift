import Foundation

/// Whose album it is, told from its songs alone.
///
/// A downloaded or cached song remembers its own artist but not its album's. Naming the album after its first song
/// put one guest's name on every compilation.
public enum AlbumCredit {
    /// What music servers call the artist of a compilation.
    static let variousArtists = "Various Artists"

    /// The artist most of an album's songs share, or "Various Artists" when none has more than half of them.
    public static func artist(of songs: [PlayableTrack]) -> String {
        let byArtist = Dictionary(grouping: songs) { song in
            if let id = song.artistId, !id.isEmpty { return id }
            return song.artist.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        guard let most = byArtist.values.max(by: { $0.count < $1.count }) else { return "" }
        guard most.count * 2 > songs.count else { return variousArtists }
        // A song keeps its whole credit ("Hoodie Allen & Connor Price") beside its main artist's id, so the shortest
        // one is the artist alone.
        return most.map(\.artist).min { $0.count < $1.count } ?? ""
    }
}
