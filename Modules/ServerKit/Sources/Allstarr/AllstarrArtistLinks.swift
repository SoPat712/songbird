import Foundation
import SongbirdModels

/// Which service artists the server treats as the same act as one library artist, and which it was told are not.
public struct AllstarrArtistLinks: Equatable, Sendable, Decodable {
    public var links: [AllstarrArtistLink]
    public var notSame: [AllstarrArtistLink]
    /// Service artists of the same name that nothing proves or rules out (session feature `artistCandidates`):
    /// the listener can say Same or Not the same of each. The server's first read of an artist asks the services
    /// for up to three seconds and goes on in the background, so an empty list may fill on a later read.
    public var candidates: [AllstarrArtistCandidate]
    /// The server is still comparing this artist with the services, usually for less than half a minute: more links
    /// may follow, and a candidate may turn out to be the artist without anyone being asked. Older servers don't say.
    public var checking: Bool

    public init(
        links: [AllstarrArtistLink] = [], notSame: [AllstarrArtistLink] = [],
        candidates: [AllstarrArtistCandidate] = [], checking: Bool = false
    ) {
        self.links = links
        self.notSame = notSame
        self.candidates = candidates
        self.checking = checking
    }

    private enum CodingKeys: String, CodingKey { case links, notSame, candidates, checking }

    /// Unknown or malformed entries are skipped rather than failing the whole answer.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        links = ((try? fields.decodeIfPresent([Lossy].self, forKey: .links)) ?? nil)?.compactMap(\.link) ?? []
        notSame = ((try? fields.decodeIfPresent([Lossy].self, forKey: .notSame)) ?? nil)?.compactMap(\.link) ?? []
        candidates =
            ((try? fields.decodeIfPresent([LossyCandidate].self, forKey: .candidates)) ?? nil)?
            .compactMap(\.candidate) ?? []
        checking = ((try? fields.decodeIfPresent(Bool.self, forKey: .checking)) ?? nil) ?? false
    }

    private struct Lossy: Decodable {
        let link: AllstarrArtistLink?
        init(from decoder: any Decoder) { link = try? AllstarrArtistLink(from: decoder) }
    }

    private struct LossyCandidate: Decodable {
        let candidate: AllstarrArtistCandidate?
        init(from decoder: any Decoder) { candidate = try? AllstarrArtistCandidate(from: decoder) }
    }
}

/// What the server tells of an artist that may be the same as another: enough to tell two same-named artists apart
/// at a glance. Every part is optional; older servers send none of it.
public struct AllstarrArtistFacts: Equatable, Sendable, Decodable {
    public struct Album: Equatable, Sendable, Decodable {
        public var title: String
        public var year: Int?
        /// The server's path to the cover.
        public var artworkPath: String?

        private enum CodingKeys: String, CodingKey { case title, year, artwork }
        private struct Artwork: Decodable { let url: String }

        public init(title: String, year: Int? = nil, artworkPath: String? = nil) {
            self.title = title
            self.year = year
            self.artworkPath = artworkPath
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            title = try fields.decode(String.self, forKey: .title)
            year = (try? fields.decodeIfPresent(Int.self, forKey: .year)) ?? nil
            artworkPath = ((try? fields.decodeIfPresent(Artwork.self, forKey: .artwork)) ?? nil)?.url
        }
    }

    public var albumCount: Int?
    public var songCount: Int?
    public var genres: [String]
    /// A few of the artist's albums, the ones best known first.
    public var albums: [Album]
    /// Album titles both artists have; nil when the server didn't compare their albums (it hadn't read them yet).
    public var sharedAlbums: [String]?
    /// How many of the listener's songs matched this artist's; nil when the server didn't say.
    public var matchedSongs: Int?
    /// What it shares with a service's artist that is already the library artist's: somebody who owns four songs of an
    /// artist shares hardly any with another service, while the two services share dozens of albums.
    public var linked: Linked?

    /// Releases in common with an artist already tied to the library's.
    public struct Linked: Equatable, Sendable, Decodable {
        public var source: String
        public var sourceName: String?
        public var albumCount: Int

        public init(source: String, sourceName: String? = nil, albumCount: Int) {
            self.source = source
            self.sourceName = sourceName
            self.albumCount = albumCount
        }
    }

    /// Whether the server said anything about what the two have in common, even that it's nothing.
    public var hasCommonGround: Bool { sharedAlbums != nil || matchedSongs != nil || linked != nil }

    public init(
        albumCount: Int? = nil, songCount: Int? = nil, genres: [String] = [], albums: [Album] = [],
        sharedAlbums: [String]? = nil, matchedSongs: Int? = nil, linked: Linked? = nil
    ) {
        self.albumCount = albumCount
        self.songCount = songCount
        self.genres = genres
        self.albums = albums
        self.sharedAlbums = sharedAlbums
        self.matchedSongs = matchedSongs
        self.linked = linked
    }

    private enum CodingKeys: String, CodingKey { case albumCount, songCount, genres, albums, inCommon }
    private struct InCommon: Decodable {
        let albums: [String]?
        let songs: Int?
        let linked: Linked?

        private enum CodingKeys: String, CodingKey { case albums, songs, linked }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            albums = try fields.decodeIfPresent([String].self, forKey: .albums)
            songs = try fields.decodeIfPresent(Int.self, forKey: .songs)
            linked = (try? fields.decodeIfPresent(Linked.self, forKey: .linked)) ?? nil
        }
    }

    /// Reads the facts beside an entry's own fields; a malformed part is left out rather than failing the entry.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        albumCount = (try? fields.decodeIfPresent(Int.self, forKey: .albumCount)) ?? nil
        songCount = (try? fields.decodeIfPresent(Int.self, forKey: .songCount)) ?? nil
        genres = (try? fields.decodeIfPresent([String].self, forKey: .genres)) ?? nil ?? []
        albums = ((try? fields.decodeIfPresent([LossyAlbum].self, forKey: .albums)) ?? nil)?.compactMap(\.album) ?? []
        let common = (try? fields.decodeIfPresent(InCommon.self, forKey: .inCommon)) ?? nil
        sharedAlbums = common?.albums
        matchedSongs = common?.songs
        linked = common?.linked
    }

    private struct LossyAlbum: Decodable {
        let album: Album?
        init(from decoder: any Decoder) { album = try? Album(from: decoder) }
    }
}

/// A service artist that might be the library artist: the same name and, so far, nothing more.
public struct AllstarrArtistCandidate: Equatable, Sendable, Decodable {
    /// allstarr's artist id.
    public var id: String
    /// The ids Songbird opens, such as `ext-deezer-artist-…`.
    public var aliases: [String]
    public var source: String
    public var sourceName: String?
    public var name: String
    /// The server's path to the artist's picture.
    public var artworkPath: String?
    /// The server's sentence for why it is offered, such as "Same name. No matched song or shared album yet."
    public var reason: String?
    public var facts: AllstarrArtistFacts

    private enum CodingKeys: String, CodingKey { case id, aliases, source, sourceName, name, artwork, reason }
    private struct Artwork: Decodable { let url: String }

    public init(
        id: String, aliases: [String] = [], source: String, sourceName: String? = nil, name: String,
        artworkPath: String? = nil, reason: String? = nil, facts: AllstarrArtistFacts = AllstarrArtistFacts()
    ) {
        self.id = id
        self.aliases = aliases
        self.source = source
        self.sourceName = sourceName
        self.name = name
        self.artworkPath = artworkPath
        self.reason = reason
        self.facts = facts
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        aliases = (try? fields.decodeIfPresent([String].self, forKey: .aliases)) ?? nil ?? []
        source = try fields.decode(String.self, forKey: .source)
        sourceName = (try? fields.decodeIfPresent(String.self, forKey: .sourceName)) ?? nil
        name = try fields.decode(String.self, forKey: .name)
        artworkPath = ((try? fields.decodeIfPresent(Artwork.self, forKey: .artwork)) ?? nil)?.url
        reason = (try? fields.decodeIfPresent(String.self, forKey: .reason)) ?? nil
        facts = (try? AllstarrArtistFacts(from: decoder)) ?? AllstarrArtistFacts()
    }

    /// The id the artist's page opens by: its older service id when it has one.
    public var pageID: String { aliases.first { $0.hasPrefix("ext-") } ?? aliases.first ?? id }
}

/// What a service artist is to the listener's library (session feature `artistIdentity`): proven to be one of its
/// artists, or sharing a name with some that nothing ties it to or rules out.
public struct AllstarrArtistIdentity: Equatable, Sendable, Decodable {
    public struct LibraryArtist: Equatable, Sendable, Decodable {
        /// The media server's id, which the library artist's page opens by.
        public var libraryId: String
        public var name: String
        public var artworkPath: String?
        /// "songs", "albums", "musicbrainz" or "fix" for a proven artist; the server's sentence in `reason` for one it
        /// could be.
        public var by: String?
        public var reason: String?
        public var facts: AllstarrArtistFacts

        private enum CodingKeys: String, CodingKey { case libraryId, name, artwork, by, reason }
        private struct Artwork: Decodable { let url: String }

        public init(
            libraryId: String, name: String, artworkPath: String? = nil, by: String? = nil, reason: String? = nil,
            facts: AllstarrArtistFacts = AllstarrArtistFacts()
        ) {
            self.libraryId = libraryId
            self.name = name
            self.artworkPath = artworkPath
            self.by = by
            self.reason = reason
            self.facts = facts
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            libraryId = try fields.decode(String.self, forKey: .libraryId)
            name = try fields.decode(String.self, forKey: .name)
            artworkPath = ((try? fields.decodeIfPresent(Artwork.self, forKey: .artwork)) ?? nil)?.url
            by = (try? fields.decodeIfPresent(String.self, forKey: .by)) ?? nil
            reason = (try? fields.decodeIfPresent(String.self, forKey: .reason)) ?? nil
            facts = (try? AllstarrArtistFacts(from: decoder)) ?? AllstarrArtistFacts()
        }
    }

    /// The library artist this service artist is proven to be.
    public var libraryArtist: LibraryArtist?
    /// Library artists of the same name it isn't tied to.
    public var couldBe: [LibraryArtist]

    public init(libraryArtist: LibraryArtist? = nil, couldBe: [LibraryArtist] = []) {
        self.libraryArtist = libraryArtist
        self.couldBe = couldBe
    }

    private enum CodingKeys: String, CodingKey { case libraryArtist, couldBe }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        libraryArtist = (try? fields.decodeIfPresent(LibraryArtist.self, forKey: .libraryArtist)) ?? nil
        couldBe = ((try? fields.decodeIfPresent([Lossy].self, forKey: .couldBe)) ?? nil)?.compactMap(\.artist) ?? []
    }

    private struct Lossy: Decodable {
        let artist: LibraryArtist?
        init(from decoder: any Decoder) { artist = try? LibraryArtist(from: decoder) }
    }
}

/// One service artist joined to, or split from, a library artist.
public struct AllstarrArtistLink: Equatable, Sendable, Decodable {
    /// Matching songs, a shared album or MusicBrainz's own record joined them, or someone fixed it by hand.
    public enum Basis: String, Sendable, Decodable { case songs, albums, musicbrainz, fix }
    /// Who a hand fix applies to: the whole household (an admin's) or only this listener.
    public enum Scope: String, Sendable, Decodable { case household, you }

    /// allstarr's artist id.
    public var id: String
    /// The ids Songbird opens, such as `ext-deezer-artist-…`.
    public var aliases: [String]
    public var source: String
    public var sourceName: String?
    public var basis: Basis
    public var scope: Scope?
    /// The library album the two share, when a shared album is what joined them.
    public var album: String?

    public init(
        id: String, aliases: [String] = [], source: String, sourceName: String? = nil, basis: Basis = .songs,
        scope: Scope? = nil, album: String? = nil
    ) {
        self.id = id
        self.aliases = aliases
        self.source = source
        self.sourceName = sourceName
        self.basis = basis
        self.scope = scope
        self.album = album
    }

    private enum CodingKeys: String, CodingKey { case id, aliases, source, sourceName, by, scope, album }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        aliases = (try? fields.decodeIfPresent([String].self, forKey: .aliases)) ?? nil ?? []
        source = try fields.decode(String.self, forKey: .source)
        sourceName = (try? fields.decodeIfPresent(String.self, forKey: .sourceName)) ?? nil
        basis = (try? fields.decodeIfPresent(Basis.self, forKey: .by)) ?? nil ?? .songs
        scope = (try? fields.decodeIfPresent(Scope.self, forKey: .scope)) ?? nil
        album = (try? fields.decodeIfPresent(String.self, forKey: .album)) ?? nil
    }

    /// The id the artist's page opens by: its older service id when it has one.
    public var pageID: String { aliases.first { $0.hasPrefix("ext-") } ?? aliases.first ?? id }

    /// Whether `itemID` names this service artist, by allstarr's id or an alias.
    public func matches(_ itemID: String) -> Bool { id == itemID || aliases.contains(itemID) }
}

/// Why an answer about two artists or two albums wasn't taken.
public enum AllstarrLinkError: Error, Equatable {
    /// A listener can't undo the household's fix; only an admin can.
    case householdFix
}

extension AllstarrService {
    /// The library artist's links, or nil on servers without artist links.
    public func artistLinks(libraryArtistID: String, session: URLSession = .api) async throws -> AllstarrArtistLinks? {
        try await sendArtistLinks(
            method: "GET", path: ["allstarr", "v1", "artists", libraryArtistID, "links"], body: nil, session: session
        )
    }

    /// Joins (`same: true`) or splits (`same: false`) a library artist and a service artist; search and artist pages
    /// follow at once.
    public func setArtistLink(
        libraryArtistID: String, serviceArtistID: String, same: Bool, session: URLSession = .api
    ) async throws -> AllstarrArtistLinks? {
        try await sendArtistLinks(
            method: "PUT", path: ["allstarr", "v1", "artists", libraryArtistID, "links", serviceArtistID],
            body: try JSONEncoder().encode(["same": same]), session: session
        )
    }

    /// Returns the pair to song matching.
    public func clearArtistLink(
        libraryArtistID: String, serviceArtistID: String, session: URLSession = .api
    ) async throws -> AllstarrArtistLinks? {
        try await sendArtistLinks(
            method: "DELETE", path: ["allstarr", "v1", "artists", libraryArtistID, "links", serviceArtistID], body: nil,
            session: session
        )
    }

    /// A candidate's or a library artist's picture, from the path the server named.
    public nonisolated func artistImageURL(_ path: String?) -> URL? { connection.allstarrArtistImageURL(path) }

    /// An album cover from the path the server named in an artist's facts.
    public nonisolated func coverURL(_ path: String?) -> URL? { connection.allstarrResourceURL(path) }

    /// What a service artist is to the listener's library, or nil where the server doesn't say (older servers, a
    /// library artist's own id, an artist the server doesn't know).
    public func artistIdentity(
        serviceArtistID: String, session: URLSession = .api
    ) async throws -> AllstarrArtistIdentity? {
        guard supports(.artistIdentity) else { return nil }
        // With the artist's albums read, the server can say which album titles each library artist shares with it.
        var request = URLRequest(
            url: try connection.url(
                path: ["allstarr", "v1", "artists", serviceArtistID],
                query: [URLQueryItem(name: "include", value: "albums")]
            ))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch response.statusCode {
        case 200:
            let identity = try JSONDecoder().decode(AllstarrArtistIdentity.self, from: data)
            return identity.libraryArtist == nil && identity.couldBe.isEmpty ? nil : identity
        case 404: return nil
        default: throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
    }

    private func sendArtistLinks(
        method: String, path: [String], body: Data?, session: URLSession
    ) async throws -> AllstarrArtistLinks? {
        guard supports(.artistLinks) else { return nil }
        let data = try await sendLinks(method: method, path: path, body: body, session: session)
        return try data.map { try JSONDecoder().decode(AllstarrArtistLinks.self, from: $0) }
    }

    /// Reads or changes an artist's or an album's links; nil when the server doesn't know one of the two.
    func sendLinks(method: String, path: [String], body: Data?, session: URLSession) async throws -> Data? {
        var request = URLRequest(url: try connection.url(path: path, query: []))
        request.httpMethod = method
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch response.statusCode {
        case 200: return data
        case 404: return nil
        case 403 where (try? JSONDecoder().decode([String: String].self, from: data))?["code"] == "household_fix":
            throw AllstarrLinkError.householdFix
        default: throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
    }
}
