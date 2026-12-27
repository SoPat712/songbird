import Foundation
import JellyfinAPI
import SongbirdModels

extension JellyfinLibrary {
    /// Returns playable recommendations, falling back to Similar Items when Instant Mix is unavailable or empty.
    /// Songs without genres often get nothing from either, so Autoplay then mixes from the song's artist and
    /// album, and finally shuffles the artist's songs, rather than letting the queue run dry.
    public func similarTracks(to itemId: String, limit: Int = 20) async throws -> [PlayableTrack] {
        guard limit > 0, let count = Int32(exactly: limit) else { return [] }
        if connection.isAllstarr {
            return try await freshAllstarrAutoplay(to: itemId, limit: limit)
        }
        if let tracks = try? await instantMix(from: itemId, count: count, excluding: itemId, limit: limit),
            !tracks.isEmpty
        {
            return tracks
        }
        try Task.checkCancellation()
        if let response = try? await client.getSimilarItems(
            .init(
                path: .init(itemId: itemId),
                query: .init(userId: connection.userId, limit: count, fields: [.mediaSources, .mediaStreams])
            ))
        {
            let tracks = recommendationTracks(try response.ok.body.json.items ?? [], excluding: itemId, limit: limit)
            if !tracks.isEmpty { return tracks }
        }
        try Task.checkCancellation()
        let item = try await client.getItem(.init(path: .init(itemId: itemId), query: .init(userId: connection.userId)))
            .ok.body.json
        let artistId = item.albumArtists?.first?.id ?? item.artistItems?.first?.id
        for seed in [artistId, item.albumId].compactMap({ $0 }) where !seed.isEmpty {
            try Task.checkCancellation()
            if let tracks = try? await instantMix(from: seed, count: count, excluding: itemId, limit: limit),
                !tracks.isEmpty
            {
                return tracks
            }
        }
        guard let artistId, !artistId.isEmpty else { return [] }
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.recursive = true
        query.includeItemTypes = [.audio]
        query.artistIds = [artistId]
        query.sortBy = [.random]
        query.limit = count
        query.fields = [.mediaSources, .mediaStreams]
        let response = try await client.getItems(.init(query: query))
        return recommendationTracks(try response.ok.body.json.items ?? [], excluding: itemId, limit: limit)
    }

    public func autoplayTracks(
        to itemId: String, limit: Int, seeds: [String], exclude: [String]
    ) async throws -> [PlayableTrack] {
        guard connection.isAllstarr else { return try await similarTracks(to: itemId, limit: limit) }
        return try await freshAllstarrAutoplay(to: itemId, limit: limit, seeds: seeds, exclude: exclude)
    }

    /// An artist's radio. allstarr makes one from songs and answers "not found" for an artist, so a few of the artist's
    /// own stand for them, one of which begins it. Elsewhere, and for an artist without songs of their own there, it is
    /// the server's mix for the artist, and at last their songs in any order.
    public func artistRadio(id: String, limit: Int) async throws -> [PlayableTrack] {
        try await artistRadio(id: id, limit: limit, session: .api)
    }

    func artistRadio(id: String, limit: Int, session: URLSession) async throws -> [PlayableTrack] {
        guard limit > 0, let count = Int32(exactly: limit) else { return [] }
        if connection.isAllstarr {
            let own = (try? await artistSongs(id: id, startIndex: 0, limit: 200).songs.map(\.track).shuffled()) ?? []
            try Task.checkCancellation()
            if let first = own.first,
                let tracks = try? await freshAllstarrAutoplay(
                    to: first.id, limit: limit - 1, seeds: own.dropFirst().prefix(3).map(\.id), session: session),
                !tracks.isEmpty
            {
                return [first] + tracks
            }
            try Task.checkCancellation()
        }
        if let tracks = try? await instantMix(from: id, count: count, excluding: id, limit: limit), !tracks.isEmpty {
            return tracks
        }
        try Task.checkCancellation()
        let own = try await artistSongs(id: id, startIndex: 0, limit: 200).songs.map(\.track)
        return Array(own.shuffled().prefix(limit))
    }

    private func instantMix(
        from seed: String, count: Int32, excluding itemId: String, limit: Int
    ) async throws -> [PlayableTrack] {
        let response = try await client.getInstantMixFromItem(
            .init(
                path: .init(itemId: seed),
                query: .init(userId: connection.userId, limit: count, fields: [.mediaSources, .mediaStreams])
            ))
        return recommendationTracks(try response.ok.body.json.items ?? [], excluding: itemId, limit: limit)
    }

    private func recommendationTracks(
        _ items: [Components.Schemas.BaseItemDto], excluding itemId: String, limit: Int
    ) -> [PlayableTrack] {
        var seen: Set<String> = [itemId]
        return items.compactMap { item -> PlayableTrack? in
            guard item._type == nil || item._type?.value1 == .audio,
                let track = try? playableTrack(from: item), seen.insert(track.id).inserted
            else { return nil }
            return track
        }.prefix(limit).map { $0 }
    }
}
