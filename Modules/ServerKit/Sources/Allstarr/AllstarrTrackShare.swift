import Foundation
import SongbirdModels

/// A song's public page at one service.
public struct AllstarrShareLink: Decodable, Equatable, Sendable {
    /// The service's id, as its icon is asked for.
    public let provider: String
    public let name: String
    public let url: URL

    public init(provider: String, name: String, url: URL) {
        self.provider = provider
        self.name = name
        self.url = url
    }
}

extension AllstarrService {
    /// The song's page at each service that has it, none when no service with public pages does. The first time, a
    /// library song may be looked up at a service, which takes a few seconds.
    public func shareLinks(for trackId: String, session: URLSession = .api) async throws -> [AllstarrShareLink] {
        guard supports(.trackShare) else { return [] }
        let data = try await sendLinks(
            method: "GET", path: ["allstarr", "v1", "tracks", trackId, "share"], body: nil, session: session)
        return try data.map { try JSONDecoder().decode(ShareAnswer.self, from: $0).services } ?? []
    }
}

private struct ShareAnswer: Decodable {
    let services: [AllstarrShareLink]
}
