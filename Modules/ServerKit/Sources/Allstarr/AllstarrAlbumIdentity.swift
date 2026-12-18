import Foundation
import SongbirdModels

/// What a service album is to the listener's library (session feature `albumIdentity`, Allstarr 183fbf2d): the
/// library album it is proven to be by its songs, or the library albums of the same artist and title it could be,
/// and which of its rows are the listener's own songs. Titles and song counts alone never join two albums.
public struct AllstarrAlbumIdentity: Equatable, Sendable {
    public struct LibraryAlbum: Equatable, Sendable, Decodable {
        /// The media server's id, which the library album's page opens by.
        public var libraryId: String
        public var title: String
        /// The server's path to the library album's cover.
        public var artworkPath: String?
        public var year: Int?
        /// How many songs the library album has.
        public var songCount: Int?
        /// How it was proven: "songs" (the listener's own recordings are on it) or "titles" (every song of the
        /// shorter of the two albums is on the other). Nil on an album it only could be.
        public var by: String?
        /// The server's sentence for an album it could be, such as "Same title and artist. Shares 1 of its 2 songs."
        public var reason: String?
        /// The service album's rows that are the listener's songs on this library album. `ownedSongs` on the wire
        /// is this list's length.
        public var ownedTracks: [OwnedTrack]

        private enum CodingKeys: String, CodingKey {
            case libraryId, title, artwork, year, songCount, by, reason, ownedTracks
        }
        private struct Artwork: Decodable { let url: String }

        public init(
            libraryId: String, title: String, artworkPath: String? = nil, year: Int? = nil, songCount: Int? = nil,
            by: String? = nil, reason: String? = nil, ownedTracks: [OwnedTrack] = []
        ) {
            self.libraryId = libraryId
            self.title = title
            self.artworkPath = artworkPath
            self.year = year
            self.songCount = songCount
            self.by = by
            self.reason = reason
            self.ownedTracks = ownedTracks
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            libraryId = try fields.decode(String.self, forKey: .libraryId)
            title = try fields.decode(String.self, forKey: .title)
            artworkPath = ((try? fields.decodeIfPresent(Artwork.self, forKey: .artwork)) ?? nil)?.url
            year = (try? fields.decodeIfPresent(Int.self, forKey: .year)) ?? nil
            songCount = (try? fields.decodeIfPresent(Int.self, forKey: .songCount)) ?? nil
            by = (try? fields.decodeIfPresent(String.self, forKey: .by)) ?? nil
            reason = (try? fields.decodeIfPresent(String.self, forKey: .reason)) ?? nil
            ownedTracks =
                ((try? fields.decodeIfPresent([Lossy<OwnedTrack>].self, forKey: .ownedTracks)) ?? nil)?
                .compactMap(\.value) ?? []
        }
    }

    /// One row of the service album and the listener's own song it is.
    public struct OwnedTrack: Equatable, Sendable, Decodable {
        /// The row's id in the album's `tracks`.
        public var id: String
        public var libraryItemId: String

        public init(id: String, libraryItemId: String) {
            self.id = id
            self.libraryItemId = libraryItemId
        }
    }

    /// The library album this service album is proven to be.
    public var libraryAlbum: LibraryAlbum?
    /// Library albums of the same artist and title that its songs don't prove it to be, or several that they do.
    public var couldBe: [LibraryAlbum]
    /// The album's rows that are the listener's own, under every id a row goes by (allstarr's and the older ids pages
    /// hold), each with the library song it is. A row is the listener's when it carries a library song of its own
    /// or an album above names it; an album's own count covers that one library album only, so a page counts these.
    public var ownedRows: [String: String]
    /// How many of the album's rows are the listener's, each row once.
    public var ownedRowCount: Int

    public init(
        libraryAlbum: LibraryAlbum? = nil, couldBe: [LibraryAlbum] = [], ownedRows: [String: String] = [:],
        ownedRowCount: Int = 0
    ) {
        self.libraryAlbum = libraryAlbum
        self.couldBe = couldBe
        self.ownedRows = ownedRows
        self.ownedRowCount = ownedRowCount
    }

    /// Reads `GET /allstarr/v1/albums/{id}?include=tracks`. Without the rows (`tracks` absent) the owned rows are
    /// known by allstarr's ids only.
    public init(answer data: Data) throws {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        libraryAlbum = answer.libraryAlbum?.value
        couldBe = answer.couldBe?.compactMap(\.value) ?? []
        var named: [String: String] = [:]
        for album in [libraryAlbum].compactMap({ $0 }) + couldBe {
            for pair in album.ownedTracks where named[pair.id] == nil { named[pair.id] = pair.libraryItemId }
        }
        var rows: [String: String] = [:]
        var count = 0
        if let tracks = answer.tracks {
            for row in tracks.compactMap(\.value) {
                guard let song = row.libraryItemId ?? named[row.id] else { continue }
                count += 1
                for id in [row.id] + (row.aliases ?? []) where rows[id] == nil { rows[id] = song }
            }
        } else {
            rows = named
            count = named.count
        }
        ownedRows = rows
        ownedRowCount = count
    }

    private struct Answer: Decodable {
        let libraryAlbum: Lossy<LibraryAlbum>?
        let couldBe: [Lossy<LibraryAlbum>]?
        let tracks: [Lossy<Row>]?
    }

    private struct Row: Decodable {
        let id: String
        let aliases: [String]?
        let libraryItemId: String?
    }

    /// An entry this build can't read is left out instead of failing the answer.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }
}

extension AllstarrService {
    /// What a service album is to the listener's library and which of its rows are theirs, or nil where the server
    /// doesn't say: an older server, an album it doesn't know, or one with no library album and no owned row.
    /// The first read of an album opened from search asks its service (260–760 ms on a real library, 140–330 after),
    /// so it belongs after the page is up, never before it.
    public func albumIdentity(serviceAlbumID: String, session: URLSession = .api) async throws -> AllstarrAlbumIdentity?
    {
        guard supports(.albumIdentity) else { return nil }
        var request = URLRequest(
            url: try connection.url(
                path: ["allstarr", "v1", "albums", serviceAlbumID],
                query: [URLQueryItem(name: "include", value: "tracks")]
            ))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch response.statusCode {
        case 200:
            let identity = try AllstarrAlbumIdentity(answer: data)
            return identity.libraryAlbum == nil && identity.couldBe.isEmpty && identity.ownedRows.isEmpty
                ? nil : identity
        case 404: return nil
        default: throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
    }
}
