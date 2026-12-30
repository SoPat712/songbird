import Foundation

/// What a person can decide about a library album (session feature `albumLinks`): the service albums shown as it, the
/// ones somebody said are another album, and the ones of its title and artist that nothing settles.
public struct AllstarrAlbumLinks: Equatable, Sendable {
    /// `basis` says whether the songs or a person joined them.
    public var links: [AllstarrAlbumTwins.Twin]
    public var notSame: [AllstarrAlbumTwins.Twin]
    public var candidates: [AllstarrAlbumTwins.Twin]

    public init(
        links: [AllstarrAlbumTwins.Twin] = [], notSame: [AllstarrAlbumTwins.Twin] = [],
        candidates: [AllstarrAlbumTwins.Twin] = []
    ) {
        self.links = links
        self.notSame = notSame
        self.candidates = candidates
    }

    static func decode(_ data: Data, connection: JellyfinConnection) throws -> AllstarrAlbumLinks {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        func twins(_ albums: [AllstarrAlbumTwins.Lossy<AllstarrAlbumTwins.Ref>]?) -> [AllstarrAlbumTwins.Twin] {
            albums?.compactMap { $0.value?.twin(connection: connection) } ?? []
        }
        return AllstarrAlbumLinks(
            links: twins(answer.links), notSame: twins(answer.notSame), candidates: twins(answer.candidates))
    }

    private struct Answer: Decodable {
        let links: [AllstarrAlbumTwins.Lossy<AllstarrAlbumTwins.Ref>]?
        let notSame: [AllstarrAlbumTwins.Lossy<AllstarrAlbumTwins.Ref>]?
        let candidates: [AllstarrAlbumTwins.Lossy<AllstarrAlbumTwins.Ref>]?
    }
}

extension AllstarrService {
    /// The library album's links, or nil on servers without album links. An album's first read waits for the services,
    /// as its page's does.
    public func albumLinks(libraryAlbumID: String, session: URLSession = .api) async throws -> AllstarrAlbumLinks? {
        try await sendAlbumLinks(method: "GET", path: [libraryAlbumID, "links"], session: session)
    }

    /// Joins (`same: true`) or splits (`same: false`) a library album and a service album; album pages follow at once.
    @discardableResult
    public func setAlbumLink(
        libraryAlbumID: String, serviceAlbumID: String, same: Bool, session: URLSession = .api
    ) async throws -> AllstarrAlbumLinks? {
        try await sendAlbumLinks(
            method: "PUT", path: [libraryAlbumID, "links", serviceAlbumID],
            body: try JSONEncoder().encode(["same": same]), session: session)
    }

    /// Takes the listener's answer back, so the songs decide again.
    @discardableResult
    public func clearAlbumLink(
        libraryAlbumID: String, serviceAlbumID: String, session: URLSession = .api
    ) async throws -> AllstarrAlbumLinks? {
        try await sendAlbumLinks(
            method: "DELETE", path: [libraryAlbumID, "links", serviceAlbumID], session: session)
    }

    private func sendAlbumLinks(
        method: String, path: [String], body: Data? = nil, session: URLSession
    ) async throws -> AllstarrAlbumLinks? {
        guard supports(.albumLinks) else { return nil }
        let data = try await sendLinks(
            method: method, path: ["allstarr", "v1", "albums"] + path, body: body, session: session)
        return try data.map { try AllstarrAlbumLinks.decode($0, connection: connection) }
    }
}
