import Foundation
import SongbirdModels

/// Something on an album page's "Featured on" shelf. Plain Jellyfin lists the listener's playlists;
/// allstarr adds the Made for you mixes and synced playlists that hold songs from the album.
enum AlbumFeature: Identifiable, Hashable, Sendable {
    case playlist(PlaylistAppearance)
    case mix(AllstarrAppearance)

    var id: String {
        switch self {
        case .playlist(let appearance): "playlist:\(appearance.id)"
        case .mix(let appearance): "mix:\(appearance.id)"
        }
    }

    /// How many of the album's songs it holds.
    var songCount: Int {
        switch self {
        case .playlist(let appearance): appearance.songCount
        case .mix(let appearance): appearance.songCount
        }
    }

    /// allstarr's mixes and synced playlists, joined by the playlists Songbird found itself, most songs first. allstarr
    /// doesn't know playlists made in Jellyfin itself. A playlist both found shows once with allstarr's count, and
    /// a mix saved into the listener's apps stays a mix rather than also showing as its playlist.
    static func merged(_ appearances: [AllstarrAppearance], playlists: [PlaylistAppearance]) -> [AlbumFeature] {
        let scanned = Dictionary(playlists.map { ($0.id, $0.playlist) }, uniquingKeysWith: { first, _ in first })
        var mixIDs: Set<String> = []
        var playlistIDs: Set<String> = []
        var features: [AlbumFeature] = []
        for appearance in appearances {
            switch appearance.kind {
            case .mix:
                guard mixIDs.insert(appearance.id).inserted else { continue }
                if let playlistId = appearance.playlistId { playlistIDs.insert(playlistId) }
                features.append(.mix(appearance))
            case .playlist:
                let id = appearance.playlistId ?? appearance.id
                guard playlistIDs.insert(id).inserted else { continue }
                // Songbird's own copy carries the playlist's real length for its page.
                let playlist =
                    scanned[id]
                    ?? PlaylistSummary(
                        id: id, name: appearance.title, songCount: 0, duration: 0, artworkURL: appearance.coverURL)
                features.append(.playlist(PlaylistAppearance(playlist: playlist, songCount: appearance.songCount)))
            }
        }
        for appearance in playlists where playlistIDs.insert(appearance.id).inserted {
            features.append(.playlist(appearance))
        }
        // Ties keep allstarr's order (mixes before playlists), then Songbird's.
        return features.enumerated().sorted { left, right in
            if left.element.songCount != right.element.songCount {
                return left.element.songCount > right.element.songCount
            }
            return left.offset < right.offset
        }.map(\.element)
    }
}

/// Something on an album page's "You may also like" shelf. Jellyfin's similar albums come from the
/// library; allstarr's picks by related artists can come from a service, and open and play through allstarr.
enum AlbumSuggestion: Identifiable, Hashable, Sendable {
    case library(AlbumSummary)
    case allstarr(AllstarrSimilarAlbum)

    var id: String {
        switch self {
        case .library(let album): "album:\(album.id)"
        case .allstarr(let pick): "album:\(pick.id)"
        }
    }

    /// The suggestions without albums the page already shows: a media server's similar albums are often the artist's own.
    static func leavingOut(_ shown: [AlbumSummary], of suggestions: [AlbumSuggestion]) -> [AlbumSuggestion] {
        let ids = Set(shown.map { "album:\($0.id)" })
        return suggestions.filter { !ids.contains($0.id) }
    }

    /// allstarr's picks first, then the library's similar albums it didn't pick. Neither repeats this album.
    static func merged(
        _ picks: [AllstarrSimilarAlbum], library: [AlbumSummary], excluding albumId: String
    ) -> [AlbumSuggestion] {
        var seen: Set<String> = [albumId]
        var suggestions: [AlbumSuggestion] = []
        for pick in picks where seen.insert(pick.id).inserted {
            suggestions.append(.allstarr(pick))
        }
        for album in library where seen.insert(album.id).inserted {
            suggestions.append(.library(album))
        }
        return suggestions
    }
}
