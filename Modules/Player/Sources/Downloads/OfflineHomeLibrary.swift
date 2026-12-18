import Foundation
import SongbirdModels

/// Cached album ordering and completed-song membership for offline Home.
public struct OfflineHomeLibrary: Sendable {
    /// Downloaded tracks grouped by album, in album-title and disc/track order.
    public let albums: [[PlayableTrack]]
    /// IDs available for playlist intersections without searching song arrays.
    public let downloadedIds: Set<String>

    /// Prepares the current completed-song snapshot outside view evaluation.
    public init(items: [DownloadItem] = []) {
        let tracks = items.map(\.track)
        downloadedIds = Set(tracks.map(\.id))
        albums = Dictionary(grouping: tracks) { $0.albumId ?? "\($0.album ?? "")|\($0.artist)" }
            .values.map {
                $0.sorted {
                    if ($0.discNumber ?? 1) != ($1.discNumber ?? 1) {
                        return ($0.discNumber ?? 1) < ($1.discNumber ?? 1)
                    }
                    return ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0)
                }
            }
            .sorted { ($0.first?.album ?? "").localizedStandardCompare($1.first?.album ?? "") == .orderedAscending }
    }

    /// Whether any collection member has a completed local file.
    public func containsDownloadedItem(in collection: DownloadCollection) -> Bool {
        collection.itemIds.contains { downloadedIds.contains($0) }
    }
}
