import Foundation
import SongbirdModels

extension AllstarrService {
    /// `GET /allstarr/v1/playback/{id}` by the request id a stream's answer carried (`X-Allstarr-Playback-Request`):
    /// what was delivered and by which service, kept from the playback's start, so it answers after the stream has
    /// closed. Nil when the server no longer knows the playback.
    func playbackStatus(requestId: String, session: URLSession = .api) async throws -> PlaybackFacts? {
        try await playbackStatusData(requestId: requestId, session: session).map {
            try PlaybackFacts(status: $0, connection: connection)
        }
    }

    /// The playback's answer as the server sent it; nil when it no longer knows the playback.
    func playbackStatusData(requestId: String, session: URLSession = .api) async throws -> Data? {
        var request = URLRequest(
            url: try connection.url(path: Self.playbackStatusPath(requestId: requestId), query: []))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch response.statusCode {
        case 200: return data
        case 404: return nil
        default: throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
    }

    /// The id goes back as the stream's answer carried it: 32 hex characters. The app keeps it hyphenated, which is how
    /// a problem report sends it (`AllstarrPlaybackRequests.latest`), and sent it that way here too; the server refuses
    /// that form with a 400, so since 2026-11-17 this read never answered and a streamed song lost its quality label
    /// once its stream had closed, as before (found 2026-11-19 with Allstarr).
    nonisolated static func playbackStatusPath(requestId: String) -> [String] {
        ["allstarr", "v1", "playback", requestId.filter { $0 != "-" }.lowercased()]
    }
}

extension PlaybackFacts {
    init(status data: Data, connection: JellyfinConnection) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        let status = try decoder.decode(Status.self, from: data)
        self.init(
            provider: status.provider.map {
                AllstarrProvider(
                    id: $0.id, name: $0.name, iconURL: connection.allstarrResourceURL($0.iconUrl),
                    glyphURL: connection.allstarrResourceURL($0.glyphUrl)
                )
            },
            accountScope: nil, cached: status.cached ?? false,
            // The label reads the codec ("MP3", "FLAC"); a container such as m4a says less.
            delivered: status.delivered.map {
                AllstarrAudioFacts(
                    codec: $0.codec ?? $0.container, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate,
                    bitrate: $0.bitrate
                )
            },
            routeReason: status.routeReason, itemId: status.trackId, startedAt: status.startedAt ?? .distantPast
        )
    }

    private struct Status: Decodable {
        let delivered: BatchTrack.Format?
        let provider: BatchTrack.Provider?
        let cached: Bool?
        let routeReason: String?
        let trackId: String?
        let startedAt: Date?
    }
}
