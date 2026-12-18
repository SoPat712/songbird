import Foundation
import SongbirdModels

/// One list of a recent search's results on the car screen.
public struct CarPlaySearchSection: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case songs, albums, artists
    }

    public let kind: Kind
    public let hits: [SearchHit]

    public init(kind: Kind, hits: [SearchHit]) {
        self.kind = kind
        self.hits = hits
    }
}

/// The car can't show a keyboard, so Search lists the phone's recent searches and a recent query opens its
/// results as songs, albums and artists.
public enum CarPlaySearch {
    /// Songs, then albums, then artists, each in the results' relevance order, fitted to the car's limits.
    public static func sections(
        _ results: SearchResults, maximumItemCount: Int, maximumSectionCount: Int
    ) -> [CarPlaySearchSection] {
        var seen: Set<String> = []
        var songs: [SearchHit] = []
        var albums: [SearchHit] = []
        var artists: [SearchHit] = []
        for hit in results.merged where seen.insert(hit.id).inserted {
            switch hit {
            case .song: songs.append(hit)
            case .album: albums.append(hit)
            case .artist: artists.append(hit)
            case .playlist: break
            }
        }
        let lists: [(CarPlaySearchSection.Kind, [SearchHit])] = [
            (.songs, songs), (.albums, albums), (.artists, artists),
        ]
        let counts = CarPlayPaging.fit(
            lists.map(\.1.count), maximumItemCount: maximumItemCount, maximumSectionCount: maximumSectionCount
        )
        return zip(lists, counts).compactMap { list, count in
            count > 0 ? CarPlaySearchSection(kind: list.0, hits: Array(list.1.prefix(count))) : nil
        }
    }

    /// The songs a tapped song result plays, in result order, as the phone's results do.
    public static func songs(in results: SearchResults) -> [PlayableTrack] {
        var seen: Set<String> = []
        return results.merged.compactMap { hit in
            guard case .song(let song) = hit, seen.insert(song.id).inserted else { return nil }
            return song.track
        }
    }
}
