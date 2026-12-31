import Foundation
import SongbirdModels

/// What the listener said about a song, which their mixes, Autoplay and radio go by.
public struct AllstarrTrackFeedback: Decodable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// More of the song's main style, or of its artist when it has no tags.
        case more
        /// This one song less often.
        case less
    }

    /// Nil when nothing was said.
    public let kind: Kind?
    /// The style or artist that `more` is about.
    public let about: String?

    public init(kind: Kind?, about: String? = nil) {
        self.kind = kind
        self.about = about
    }
}

extension AllstarrService {
    /// Nil when the server doesn't know the song.
    public func feedback(on trackId: String, session: URLSession = .api) async throws -> AllstarrTrackFeedback? {
        try await sendFeedback("GET", trackId: trackId, session: session)
    }

    /// Saves what the listener says about a song, or takes it back with nil. Answers with what holds from then on.
    public func setFeedback(
        _ kind: AllstarrTrackFeedback.Kind?, on trackId: String, session: URLSession = .api
    ) async throws -> AllstarrTrackFeedback? {
        guard let kind else { return try await sendFeedback("DELETE", trackId: trackId, session: session) }
        return try await sendFeedback(
            "PUT", trackId: trackId, body: JSONEncoder().encode(["kind": kind]), session: session)
    }

    private func sendFeedback(
        _ method: String, trackId: String, body: Data? = nil, session: URLSession
    ) async throws -> AllstarrTrackFeedback? {
        guard supports(.trackFeedback) else { return nil }
        let data = try await sendLinks(
            method: method, path: ["allstarr", "v1", "tracks", trackId, "feedback"], body: body, session: session)
        return try data.map { try JSONDecoder().decode(AllstarrTrackFeedback.self, from: $0) }
    }
}
