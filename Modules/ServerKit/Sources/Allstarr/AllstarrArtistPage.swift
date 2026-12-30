import Foundation
import SongbirdModels

/// The parts of allstarr's one artist page (`GET /allstarr/v1/artists/{id}?include=page`, session feature
/// `artistPages`) that the media server alone can't give: the artist's singles and EPs apart from its albums, what it
/// appears on, similar artists and a biography.
public struct AllstarrArtistPage: Hashable, Sendable {
    /// The artist at one of the listener's services.
    public struct Service: Hashable, Sendable {
        /// The id the artist's pages and songs are asked for by.
        public let artistID: String
        /// The service's own id, by which a search can be limited to it.
        public let source: String

        public init(artistID: String, source: String) {
            self.artistID = artistID
            self.source = source
        }
    }

    public var bio: String?
    /// Albums the artist leads, newest first, as the pages open them.
    public var albums: [AlbumSummary]
    /// EPs and singles together, newest first.
    public var singles: [AlbumSummary]
    /// Releases led by someone else that the artist is on: features, soundtracks, compilations.
    public var appearsOn: [AlbumSummary]
    public var similar: [ArtistSummary]
    /// False while the services haven't answered yet; read again shortly for the rest.
    public var complete: Bool
    /// Every id the artist's songs can name them by: the library's, each service's and allstarr's own.
    public var artistIDs: Set<String>
    public var services: [Service]
    /// Up to 20 songs: the library's most played, then a service's most popular.
    public var topSongs: [LibraryTrack]

    public init(
        bio: String? = nil, albums: [AlbumSummary] = [], singles: [AlbumSummary] = [], appearsOn: [AlbumSummary] = [],
        similar: [ArtistSummary] = [], complete: Bool = true, artistIDs: Set<String> = [], services: [Service] = [],
        topSongs: [LibraryTrack] = []
    ) {
        self.bio = bio
        self.albums = albums
        self.singles = singles
        self.appearsOn = appearsOn
        self.similar = similar
        self.complete = complete
        self.artistIDs = artistIDs
        self.services = services
        self.topSongs = topSongs
    }

    /// Whether there is anything to add below the page's albums.
    public var hasShelves: Bool { !singles.isEmpty || !appearsOn.isEmpty || !similar.isEmpty || bio != nil }
}

extension AllstarrService {
    /// The artist's page, or nil where the server has no artist pages or doesn't know the artist.
    public func artistPage(id: String, session: URLSession = .api) async throws -> AllstarrArtistPage? {
        guard supports(.artistPages) else { return nil }
        let data = try await read(
            ["allstarr", "v1", "artists", id], query: [URLQueryItem(name: "include", value: "page")],
            session: session)
        guard let data else { return nil }
        return try Self.artistPage(from: data, connection: connection)
    }

    private func read(_ path: [String], query: [URLQueryItem], session: URLSession) async throws -> Data? {
        var request = URLRequest(url: try connection.url(path: path, query: query))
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

    // MARK: Decoding

    public static func artistPage(from data: Data, connection: JellyfinConnection) throws -> AllstarrArtistPage? {
        guard let page = try JSONDecoder().decode(PageAnswer.self, from: data).page else { return nil }
        func albums(_ rows: [Lossy<PageAlbum>]?) -> [AlbumSummary] {
            var seen: Set<String> = []
            return (rows ?? []).compactMap(\.value).compactMap { $0.summary(connection) }.filter {
                seen.insert($0.id).inserted
            }
        }
        let singles = (albums(page.eps) + albums(page.singles)).sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        let bio = page.bio.map(plainText).flatMap { $0.isEmpty ? nil : $0 }
        let services = (page.services ?? []).compactMap(\.value)
        var ids = Set(page.ids ?? [])
        if let artist = page.artist?.value {
            ids.formUnion([artist.id, artist.libraryId].compactMap { $0 } + (artist.aliases ?? []))
        }
        for service in services {
            ids.formUnion([service.id] + (service.aliases ?? []))
            for alias in service.aliases ?? [] {
                ServiceNames.shared.remember(service.provider?.name, forItem: alias)
            }
        }
        return AllstarrArtistPage(
            bio: bio, albums: albums(page.albums), singles: singles, appearsOn: albums(page.appearsOn),
            similar: (page.similar ?? []).compactMap(\.value).map { artist in
                ArtistSummary(
                    id: artist.libraryId ?? artist.aliases?.first ?? artist.id, name: artist.name,
                    artworkURL: connection.allstarrArtistImageURL(artist.artwork?.url)
                )
            },
            complete: page.complete ?? true, artistIDs: ids,
            services: services.compactMap { service in
                service.provider.map {
                    AllstarrArtistPage.Service(artistID: service.aliases?.first ?? service.id, source: $0.id)
                }
            },
            topSongs: (page.topSongs ?? []).compactMap(\.value).map {
                AllstarrSearch.song($0, connection: connection)
            }
        )
    }

    /// A biography as a service writes it can carry markup; the page shows plain text.
    public static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(
            of: "<br\\s*/?>|</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, character) in [
            ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"),
            ("&gt;", ">"), ("&nbsp;", " "),
        ] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private struct PageAnswer: Decodable {
    let page: Page?

    struct Page: Decodable {
        let bio: String?
        let albums: [Lossy<PageAlbum>]?
        let eps: [Lossy<PageAlbum>]?
        let singles: [Lossy<PageAlbum>]?
        let appearsOn: [Lossy<PageAlbum>]?
        let similar: [Lossy<SimilarArtist>]?
        let complete: Bool?
        let artist: Lossy<SimilarArtist>?
        let ids: [String]?
        let services: [Lossy<ServiceArtist>]?
        let topSongs: [Lossy<BatchTrack>]?
    }

    struct ServiceArtist: Decodable {
        struct Provider: Decodable {
            let id: String
            let name: String?
        }

        let id: String
        let aliases: [String]?
        let provider: Provider?
    }

    struct SimilarArtist: Decodable {
        let id: String
        let name: String
        let artwork: BatchTrack.Artwork?
        let libraryId: String?
        let aliases: [String]?
    }
}

private struct PageAlbum: Decodable {
    let id: String
    let title: String
    let artists: [BatchTrack.Ref]?
    let year: Int?
    let artwork: BatchTrack.Artwork?
    let libraryId: String?
    let aliases: [String]?

    /// The album as the album page opens it: the library's copy by its media-server id, a service's by its older id.
    func summary(_ connection: JellyfinConnection) -> AlbumSummary? {
        let id = libraryId ?? aliases?.first ?? id
        guard !id.isEmpty, !title.isEmpty else { return nil }
        let cover = connection.allstarrResourceURL(artwork?.url)
        if let cover { CoverVersions.shared.note(cover) }
        return AlbumSummary(
            id: id, title: title, artist: (artists ?? []).map(\.name).joined(separator: ", "), year: year,
            artworkURL: cover ?? libraryId.flatMap { connection.musicLibrary.artworkURL(itemId: $0, tag: nil) }
        )
    }
}
