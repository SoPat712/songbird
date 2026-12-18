import Foundation
import SongbirdModels

/// Server translations in the same line order as the track's lyrics view.
public struct AllstarrLyricsTranslation: Decodable, Equatable, Sendable {
    public var trackId: String
    public var to: String
    public var provider: String?
    public var lines: [Line]

    /// One lyric line; a nil translation means no translated text was retained.
    public struct Line: Decodable, Equatable, Sendable {
        public var index: Int
        public var source: String
        public var text: String?
        public var from: String?
    }
}

extension AllstarrService {
    /// Asks the server to translate lyrics into a BCP-47 language, or returns nil when unsupported.
    /// Throws `AllstarrServiceError.notFound` when lyrics are absent or translation is turned off.
    public func lyricsTranslation(
        trackId: String, to language: String, session: URLSession = .api
    ) async throws -> AllstarrLyricsTranslation? {
        guard supports(.lyricsTranslation) else { return nil }
        try Task.checkCancellation()
        var request = URLRequest(
            url: try connection.url(
                path: ["allstarr", "v1", "tracks", trackId, "lyrics", "translation"],
                query: [URLQueryItem(name: "to", value: language)]
            ))
        request.timeoutInterval = 15
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard response.statusCode == 200 else {
            throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
        return try JSONDecoder().decode(AllstarrLyricsTranslation.self, from: data)
    }
}
