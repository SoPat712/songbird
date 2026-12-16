import SongbirdModels
import Foundation

/// The parts of allstarr's one artist page (`GET /allstarr/v1/artists/{id}?include=page`, session feature
/// `artistPages`) that the media server alone can't give: the artist's singles and EPs apart from its albums, what it
/// appears on, similar artists and a biography.
public struct AllstarrArtistPage: Hashable, Sendable {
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

    public init(
        bio: String? = nil, albums: [AlbumSummary] = [], singles: [AlbumSummary] = [], appearsOn: [AlbumSummary] = [],
        similar: [ArtistSummary] = [], complete: Bool = true
    ) {
        self.bio = bio
        self.albums = albums
        self.singles = singles
        self.appearsOn = appearsOn
        self.similar = similar
        self.complete = complete
    }

    /// Whether there is anything to add below the page's albums.
    public var hasShelves: Bool { !singles.isEmpty || !appearsOn.isEmpty || !similar.isEmpty || bio != nil }
}

/// One upcoming show from Ticketmaster, as allstarr passes it on (session feature `concerts`).
public struct AllstarrConcert: Hashable, Sendable, Identifiable {
    public enum Status: String, Sendable {
        case onSale, offSale, notYetOnSale, cancelled, postponed, rescheduled, unknown
    }

    public let id: String
    public var name: String
    /// Ticketmaster's page for the date.
    public var url: URL?
    /// The venue's own day (`yyyy-MM-dd`) and clock time (`HH:mm`); nil while still to be announced.
    public var date: String?
    public var time: String?
    public var status: Status
    public var onSaleAt: Date?
    public var venue: String?
    public var city: String?
    public var region: String?
    public var countryCode: String?
    public var distanceKm: Double?

    public init(
        id: String, name: String, url: URL? = nil, date: String? = nil, time: String? = nil, status: Status = .unknown,
        onSaleAt: Date? = nil, venue: String? = nil, city: String? = nil, region: String? = nil,
        countryCode: String? = nil, distanceKm: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.date = date
        self.time = time
        self.status = status
        self.onSaleAt = onSaleAt
        self.venue = venue
        self.city = city
        self.region = region
        self.countryCode = countryCode
        self.distanceKm = distanceKm
    }
}

/// One artist's upcoming dates: near the listener's place first, the rest apart.
public struct AllstarrArtistConcerts: Hashable, Sendable {
    public var nearby: [AllstarrConcert]
    public var other: [AllstarrConcert]
    /// The artist has more dates than `other` lists; `artistURL` shows them all.
    public var moreDates: Bool
    public var artistURL: URL?

    public init(nearby: [AllstarrConcert], other: [AllstarrConcert], moreDates: Bool = false, artistURL: URL? = nil) {
        self.nearby = nearby
        self.other = other
        self.moreDates = moreDates
        self.artistURL = artistURL
    }

    /// Every date, soonest first.
    public var all: [AllstarrConcert] {
        (nearby + other).sorted { ($0.date ?? "9999") < ($1.date ?? "9999") }
    }

    public var isEmpty: Bool { nearby.isEmpty && other.isEmpty }
}

/// Followed artists with dates near the listener's place.
public struct AllstarrFollowedConcerts: Hashable, Sendable {
    public struct Entry: Hashable, Sendable, Identifiable {
        public var id: String { artist.id }
        public var artist: ArtistSummary
        public var nearby: [AllstarrConcert]
        public var otherCount: Int

        public init(artist: ArtistSummary, nearby: [AllstarrConcert], otherCount: Int) {
            self.artist = artist
            self.nearby = nearby
            self.otherCount = otherCount
        }
    }

    public var artists: [Entry]
    /// Followed artists still to be looked up; ask again while above zero.
    public var pending: Int

    public init(artists: [Entry], pending: Int = 0) {
        self.artists = artists
        self.pending = pending
    }

    /// Only the artists playing near the listener.
    public var nearby: [Entry] { artists.filter { !$0.nearby.isEmpty } }
}

public extension AllstarrService {
    /// The artist's page, or nil where the server has no artist pages or doesn't know the artist.
    func artistPage(id: String, session: URLSession = .api) async throws -> AllstarrArtistPage? {
        guard supports(.artistPages) else { return nil }
        let data = try await read(["allstarr", "v1", "artists", id], query: [URLQueryItem(name: "include", value: "page")],
                                  session: session)
        guard let data else { return nil }
        return try Self.artistPage(from: data, connection: connection)
    }

    /// One artist's upcoming dates. Ticketmaster allows a limited number of lookups a day, so this is read only when
    /// a person opens a page that shows them; nil where concerts aren't set up or the artist isn't listed.
    func artistConcerts(id: String, session: URLSession = .api) async throws -> AllstarrArtistConcerts? {
        guard supports(.concerts) else { return nil }
        let data = try await read(["allstarr", "v1", "artists", id, "concerts"], query: [], session: session)
        guard let data else { return nil }
        return try Self.artistConcerts(from: data, connection: connection)
    }

    /// Followed artists' upcoming dates, near the listener's place first. `lookups` artists not looked up lately are
    /// looked up during the request (0 answers at once with what is known).
    func followedConcerts(lookups: Int = 10, session: URLSession = .api) async throws -> AllstarrFollowedConcerts? {
        guard supports(.concerts) else { return nil }
        let data = try await read(
            ["allstarr", "v1", "concerts"], query: [URLQueryItem(name: "lookups", value: String(min(10, max(0, lookups))))],
            session: session
        )
        guard let data else { return nil }
        return try Self.followedConcerts(from: data, connection: connection)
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

    static func artistPage(from data: Data, connection: JellyfinConnection) throws -> AllstarrArtistPage? {
        guard let page = try JSONDecoder().decode(PageAnswer.self, from: data).page else { return nil }
        func albums(_ rows: [Lossy<PageAlbum>]?) -> [AlbumSummary] {
            var seen: Set<String> = []
            return (rows ?? []).compactMap(\.value).compactMap { $0.summary(connection) }.filter { seen.insert($0.id).inserted }
        }
        let singles = (albums(page.eps) + albums(page.singles)).sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        let bio = page.bio.map(plainText).flatMap { $0.isEmpty ? nil : $0 }
        return AllstarrArtistPage(
            bio: bio, albums: albums(page.albums), singles: singles, appearsOn: albums(page.appearsOn),
            similar: (page.similar ?? []).compactMap(\.value).map { artist in
                ArtistSummary(
                    id: artist.libraryId ?? artist.aliases?.first ?? artist.id, name: artist.name,
                    artworkURL: connection.allstarrArtistImageURL(artist.artwork?.url)
                )
            },
            complete: page.complete ?? true
        )
    }

    static func artistConcerts(from data: Data, connection: JellyfinConnection) throws -> AllstarrArtistConcerts? {
        let answer = try JSONDecoder().decode(ArtistConcertsAnswer.self, from: data)
        let concerts = AllstarrArtistConcerts(
            nearby: (answer.nearby ?? []).compactMap(\.value).map(\.concert),
            other: (answer.other ?? []).compactMap(\.value).map(\.concert),
            moreDates: answer.moreDates ?? false, artistURL: answer.artist?.url.flatMap(URL.init(string:))
        )
        return concerts.isEmpty ? nil : concerts
    }

    static func followedConcerts(from data: Data, connection: JellyfinConnection) throws -> AllstarrFollowedConcerts? {
        let answer = try JSONDecoder().decode(FollowedAnswer.self, from: data)
        let artists = (answer.artists ?? []).compactMap(\.value).map { row in
            AllstarrFollowedConcerts.Entry(
                artist: ArtistSummary(
                    id: row.artist.libraryId ?? row.artist.aliases?.first ?? row.artist.id ?? row.artist.name,
                    name: row.artist.name, artworkURL: connection.allstarrArtistImageURL(row.artist.imageUrl)
                ),
                nearby: (row.nearby ?? []).compactMap(\.value).map(\.concert), otherCount: row.otherCount ?? 0
            )
        }
        return AllstarrFollowedConcerts(artists: artists, pending: answer.pending ?? 0)
    }

    /// A biography as a service writes it can carry markup; the page shows plain text.
    static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<br\\s*/?>|</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, character) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"),
                                    ("&gt;", ">"), ("&nbsp;", " ")] {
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

private struct ConcertRow: Decodable {
    let id: String
    let name: String?
    let url: String?
    let date: String?
    let time: String?
    let status: String?
    let onSaleAt: String?
    let venue: Venue?
    let distanceKm: Double?

    struct Venue: Decodable {
        let name: String?
        let city: String?
        let region: String?
        let countryCode: String?
    }

    var concert: AllstarrConcert {
        AllstarrConcert(
            id: id, name: name ?? "", url: url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil },
            date: date, time: time, status: status.flatMap(AllstarrConcert.Status.init(rawValue:)) ?? .unknown,
            onSaleAt: onSaleAt.flatMap { try? ServerDateTranscoder().decode($0) }, venue: venue?.name,
            city: venue?.city, region: venue?.region, countryCode: venue?.countryCode, distanceKm: distanceKm
        )
    }
}

private struct ArtistConcertsAnswer: Decodable {
    let artist: Artist?
    let nearby: [Lossy<ConcertRow>]?
    let other: [Lossy<ConcertRow>]?
    let moreDates: Bool?

    struct Artist: Decodable {
        let url: String?
    }
}

private struct FollowedAnswer: Decodable {
    let artists: [Lossy<Row>]?
    let pending: Int?

    struct Row: Decodable {
        let artist: Artist
        let nearby: [Lossy<ConcertRow>]?
        let otherCount: Int?
    }

    struct Artist: Decodable {
        let id: String?
        let name: String
        let imageUrl: String?
        let libraryId: String?
        let aliases: [String]?
    }
}
