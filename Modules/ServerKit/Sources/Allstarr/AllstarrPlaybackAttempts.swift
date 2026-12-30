import Foundation

/// How the server's music services answered one playback, in the order it tried them (`playbackAttempts`).
public struct AllstarrPlaybackAttempts: Equatable, Sendable {
    public struct Attempt: Equatable, Sendable {
        public enum Outcome: String, Sendable {
            case rateLimited = "rate-limited"
            /// The service, or its proxy, refused the server.
            case blocked
            case notFound = "not-found"
            case timedOut = "timed-out"
            /// Skipped while it cools down after an earlier refusal.
            case paused
            /// It sent a file that can't be played.
            case unplayable
            /// Any other failure, and outcomes a newer server adds.
            case unavailable
        }

        public let providerId: String
        public let providerName: String
        public let outcome: Outcome
        public let retryAfterSeconds: Int?

        public init(providerId: String, providerName: String, outcome: Outcome, retryAfterSeconds: Int? = nil) {
            self.providerId = providerId
            self.providerName = providerName
            self.outcome = outcome
            self.retryAfterSeconds = retryAfterSeconds
        }
    }

    /// The playback failed: no service could serve the song.
    public let failed: Bool
    /// The soonest a service said to try again, when every one tried gave a time.
    public let retryAfterSeconds: Int?
    public let attempts: [Attempt]

    public init(failed: Bool, retryAfterSeconds: Int? = nil, attempts: [Attempt]) {
        self.failed = failed
        self.retryAfterSeconds = retryAfterSeconds
        self.attempts = attempts
    }

    /// Reads the attempts from a playback's answer; nil when it carries none (a server without the feature).
    public init?(status data: Data) throws {
        let body = try JSONDecoder().decode(Body.self, from: data)
        guard let attempts = body.attempts else { return nil }
        self.init(
            failed: body.outcome == "failed", retryAfterSeconds: body.retryAfterSeconds.map { Int($0.rounded(.up)) },
            attempts: attempts.compactMap { attempt in
                guard let id = attempt.providerId else { return nil }
                return Attempt(
                    providerId: id, providerName: attempt.providerName ?? id,
                    outcome: attempt.outcome.flatMap(Attempt.Outcome.init(rawValue:)) ?? .unavailable,
                    retryAfterSeconds: attempt.retryAfterSeconds.map { Int($0.rounded(.up)) }
                )
            }
        )
    }

    private struct Body: Decodable {
        let outcome: String?
        let retryAfterSeconds: Double?
        let attempts: [Item]?
    }

    private struct Item: Decodable {
        let providerId: String?
        let providerName: String?
        let outcome: String?
        let retryAfterSeconds: Double?
    }
}

extension AllstarrService {
    /// Which services the server tried for a playback, by the request id its stream's answer carried. Failed streams
    /// carry the id too, so a song that never started can say why. Nil without the feature or when the server no
    /// longer knows the playback.
    public func playbackAttempts(
        requestId: String, session: URLSession = .api
    ) async throws -> AllstarrPlaybackAttempts? {
        guard supports(.playbackAttempts),
            let data = try await playbackStatusData(requestId: requestId, session: session)
        else { return nil }
        return try AllstarrPlaybackAttempts(status: data)
    }
}
