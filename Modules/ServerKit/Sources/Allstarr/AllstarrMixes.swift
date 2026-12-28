import Foundation
import SongbirdModels

/// The listener's mixes (`GET /allstarr/v1/mixes` and `…/mixes/{id}/rows`), in place of the retired API's `mixes` and
/// `mixes/{id}/items`. A mix's id is allstarr's own (`mix_<32 hex>`); the routes take the older dashed spelling too,
/// which a queue or a page saved before the move still holds (`AllstarrMixID`).
enum AllstarrMixes {
    static func listRequest(timeZoneId: String?, connection: JellyfinConnection) throws -> URLRequest {
        request(
            try connection.url(
                path: ["allstarr", "v1", "mixes"],
                query: timeZoneId.map { [URLQueryItem(name: "timeZoneId", value: $0)] } ?? []
            ), connection: connection)
    }

    static func rowsRequest(mixId: String, connection: JellyfinConnection) throws -> URLRequest {
        request(
            try connection.url(path: ["allstarr", "v1", "mixes", mixId, "rows"], query: []), connection: connection)
    }

    /// The mixes in the server's order. A row this build can't read is left out instead of failing the list.
    static func mixes(from data: Data, connection: JellyfinConnection) throws -> [AllstarrMix] {
        try JSONDecoder().decode(ListAnswer.self, from: data).mixes.compactMap(\.value).map { row in
            // The mix keeps the service's id; its name goes to the shared names every page reads.
            if let source = row.source, let name = row.sourceName { ServiceNames.shared.remember(name, for: source) }
            return AllstarrMix(
                id: row.id, kind: row.kind, name: row.name, description: row.description ?? "",
                state: AllstarrMix.State(rawValue: row.state) ?? .empty,
                itemCount: row.itemCount, duration: Double(row.durationMs) / 1_000,
                updatedAt: row.updatedAt.flatMap { try? ServerDateTranscoder().decode($0) },
                coverURL: resource(row.coverUrl, connection), inApps: row.inApps ?? false,
                // `playlistId` is allstarr's own `pl_` id; the playlist page opens by the media server's.
                playlistId: row.playlistLibraryId,
                artworkURLs: row.artworkUrls.map { $0.compactMap { resource($0, connection) } },
                section: row.section, source: row.source, sourcePlaylistId: row.sourcePlaylistId
            )
        }
    }

    /// A mix's songs in its order, as the ids the app plays and browses by. They come as light rows: whole tracks
    /// (`…/mixes/{id}/tracks`) took 379–402 ms for a mix that the retired API listed in 2–4 ms (Allstarr),
    /// so Allstarr added rows that carry what a list row and the player need and no more. Marks and play counts come
    /// from the facts route, as on every other list.
    static func rows(from data: Data, connection: JellyfinConnection) throws -> [PlayableTrack] {
        try JSONDecoder().decode(RowsAnswer.self, from: data).rows.compactMap(\.value).map { row in
            PlayableTrack(
                id: row.libraryItemId ?? row.aliases.first(where: { $0.hasPrefix("ext-") }) ?? row.aliases.first
                    ?? row.id,
                title: row.title, artist: row.artists.map(\.name).joined(separator: ", "),
                artistId: row.artists.first?.pageID, artists: row.artists.credits, album: row.album?.name,
                albumId: row.album?.pageID,
                duration: row.durationMs.map { Double($0) / 1_000 },
                artworkURL: resource(row.artwork?.url, connection)
                    // A library song whose row names no cover has its album's, else its own, as the retired API's items
                    // did.
                    ?? (row.album?.libraryId ?? row.libraryItemId).flatMap {
                        try? connection.url(
                            path: ["Items", $0, "Images", "Primary"],
                            query: [
                                URLQueryItem(name: "fillWidth", value: "600"),
                                URLQueryItem(name: "quality", value: "90"),
                            ])
                    }
            )
        }
    }

    private static func request(_ url: URL, connection: JellyfinConnection) -> URLRequest {
        var request = URLRequest(url: url)
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func resource(_ path: String?, _ connection: JellyfinConnection) -> URL? {
        let url = connection.allstarrResourceURL(path)
        if let url { CoverVersions.shared.note(url) }
        return url
    }

    private struct ListAnswer: Decodable {
        let mixes: [Lossy<Row>]
    }

    private struct RowsAnswer: Decodable {
        let rows: [Lossy<SongRow>]
    }

    private struct SongRow: Decodable {
        let id: String
        let aliases: [String]
        let libraryItemId: String?
        let title: String
        let artists: [BatchTrack.Ref]
        let album: BatchTrack.Ref?
        let durationMs: Int64?
        let artwork: BatchTrack.Artwork?
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: any Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    private struct Row: Decodable {
        let id: String
        let kind: String
        let name: String
        let description: String?
        let state: String
        let itemCount: Int
        let durationMs: Int64
        let updatedAt: String?
        let coverUrl: String?
        let inApps: Bool?
        let playlistLibraryId: String?
        let artworkUrls: [String]?
        let section: String?
        let source: String?
        let sourceName: String?
        let sourcePlaylistId: String?
    }
}

extension AllstarrService {
    /// Sends one of allstarr's reads outside the generated client and gives its body, with the errors the generated
    /// client's calls give.
    nonisolated func readData(for request: URLRequest, session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        let policy = connection.securityPolicy
        let (data, response) = try await NetworkRetryPolicy.standard.run {
            _ -> NetworkAttemptResult<(Data, URLResponse)> in
            let (body, answer) = try await policy.data(for: request, session: session)
            return NetworkRetryPolicy.outcome(body, answer)
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AllstarrServiceError.unavailable }
        guard (200..<300).contains(http.statusCode) else {
            throw AllstarrServiceError.response(status: http.statusCode, data: data)
        }
        return data
    }
}
