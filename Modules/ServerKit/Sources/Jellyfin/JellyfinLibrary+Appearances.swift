import SongbirdModels
import Foundation
import JellyfinAPI

public extension JellyfinLibrary {
    /// The listener's playlists that include songs from an album, most songs first. Jellyfin has no reverse
    /// lookup, so each playlist's albums are read once and kept until its song count changes.
    func playlists(featuringAlbum albumId: String) async throws -> [PlaylistAppearance] {
        let playlists = try await playlists()
        let scope = "\(connection.baseURL.absoluteString)|\(connection.userId)"
        let index = PlaylistAlbumIndex.shared
        let counts = await withTaskGroup(of: (String, Int).self) { group in
            var results: [String: Int] = [:]
            var next = playlists.startIndex
            func start() {
                guard next < playlists.endIndex else { return }
                let playlist = playlists[next]
                next += 1
                group.addTask {
                    let albums = try? await index.albums(scope: scope, playlist: playlist) {
                        try await self.playlistAlbumCounts(playlist.id)
                    }
                    return (playlist.id, albums?[albumId] ?? 0)
                }
            }
            // Two at a time: allstarr's synced playlists each cost the server many service lookups, and an album
            // page opening while fourteen loaded at once slowed everything else (allstarr, 2026-11-08).
            for _ in 0..<2 { start() }
            while let (id, count) = await group.next() {
                results[id] = count
                start()
            }
            return results
        }
        var appearances: [PlaylistAppearance] = []
        for playlist in playlists {
            guard let count = counts[playlist.id], count > 0 else { continue }
            appearances.append(PlaylistAppearance(playlist: playlist, songCount: count))
        }
        // Most songs first; ties keep the server's order (newest playlist first).
        let order = Dictionary(playlists.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return appearances.sorted { left, right in
            if left.songCount != right.songCount { return left.songCount > right.songCount }
            return order[left.id, default: 0] < order[right.id, default: 0]
        }
    }
}

extension JellyfinLibrary {
    /// How many of a playlist's songs come from each album.
    func playlistAlbumCounts(_ playlistId: String) async throws -> [String: Int] {
        var query = Operations.GetPlaylistItems.Input.Query()
        query.userId = connection.userId
        query.limit = 500
        query.fields = []
        query.enableImages = false
        query.enableUserData = false
        var counts: [String: Int] = [:]
        var read = 0
        while true {
            try Task.checkCancellation()
            query.startIndex = Int32(exactly: read)
            let response = try await client.getPlaylistItems(.init(path: .init(playlistId: playlistId), query: query))
            let page = try response.ok.body.json
            let batch = page.items ?? []
            read += batch.count
            for item in batch {
                if let album = item.albumId, !album.isEmpty { counts[album, default: 0] += 1 }
            }
            if batch.isEmpty || batch.count < 500 || page.totalRecordCount.map({ read >= Int($0) }) == true { break }
        }
        return counts
    }
}

/// Each playlist's albums for this run of the app, re-read when the playlist's song count changes.
actor PlaylistAlbumIndex {
    static let shared = PlaylistAlbumIndex()

    private struct Entry {
        let songCount: Int
        let albums: [String: Int]
    }

    private var entries: [String: Entry] = [:]
    /// Loads in flight, so two album pages opening together share one request per playlist.
    private var loading: [String: Task<[String: Int], any Error>] = [:]

    func albums(
        scope: String, playlist: PlaylistSummary, load: @escaping @Sendable () async throws -> [String: Int]
    ) async throws -> [String: Int] {
        let key = "\(scope)|\(playlist.id)"
        if let entry = entries[key], entry.songCount == playlist.songCount { return entry.albums }
        if let task = loading[key] { return try await task.value }
        let task = Task { try await load() }
        loading[key] = task
        defer { loading[key] = nil }
        let albums = try await task.value
        entries[key] = Entry(songCount: playlist.songCount, albums: albums)
        return albums
    }

    func removeAll() {
        entries.removeAll()
        loading.removeAll()
    }
}
