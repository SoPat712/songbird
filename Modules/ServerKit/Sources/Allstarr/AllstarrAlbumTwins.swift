import Foundation
import SongbirdModels

/// What a library album is on the listener's services (session feature `albumTwins`): the one service album it is
/// proven to be, with that album's songs the library lacks, or the service albums it could be. A library album of
/// two songs can then offer the rest of the album.
public struct AllstarrAlbumTwins: Hashable, Sendable {
    /// A service album the library album is, or could be.
    public struct Twin: Hashable, Sendable, Identifiable {
        /// allstarr's own id for the album.
        public var id: String
        /// The id the album page opens by: the media server's or the service's older `ext-` id. Nil when the server
        /// sends only allstarr's own, which the page can't open.
        public var pageID: String?
        public var title: String
        public var artworkURL: URL?
        public var provider: AllstarrProvider?
        public var year: Int?
        public var songCount: Int?
        /// The server's sentence for an album it only could be, such as "Same title and artist. Has 1 of the 2
        /// songs here."
        public var reason: String?

        public init(
            id: String, pageID: String? = nil, title: String, artworkURL: URL? = nil, provider: AllstarrProvider? = nil,
            year: Int? = nil,
            songCount: Int? = nil, reason: String? = nil
        ) {
            self.id = id
            self.pageID = pageID
            self.title = title
            self.artworkURL = artworkURL
            self.provider = provider
            self.year = year
            self.songCount = songCount
            self.reason = reason
        }
    }

    /// The service album every library song is proven to be on.
    public var serviceAlbum: Twin?
    /// That album's songs the library doesn't have, in album order, each with its place on it. Empty when the
    /// library has the whole album or nothing is proven.
    public var missingSongs: [LibraryTrack]
    /// Service albums of the same title and artist that nothing proves, or several proven editions on one service.
    public var couldBe: [Twin]

    public init(serviceAlbum: Twin? = nil, missingSongs: [LibraryTrack] = [], couldBe: [Twin] = []) {
        self.serviceAlbum = serviceAlbum
        self.missingSongs = missingSongs
        self.couldBe = couldBe
    }

    /// Reads `GET /allstarr/v1/albums/{libraryAlbumId}`; nil when it names no service album.
    static func decode(_ data: Data, connection: JellyfinConnection) throws -> AllstarrAlbumTwins? {
        let decoder = JSONDecoder()
        // Songs carry ISO-8601 lastPlayedAt strings, which the default numeric dates reject.
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        let answer = try decoder.decode(Answer.self, from: data)
        let missing =
            answer.missingSongs?.compactMap(\.value).map {
                LibraryTrack(
                    track: $0.playable(connection: connection), playCount: $0.playCount ?? 0, isFavorite: $0.saved,
                    isExplicit: $0.explicit)
            } ?? []
        var serviceAlbum = answer.serviceAlbum?.value.flatMap { $0.twin(connection: connection) }
        // The missing songs name the album by an id its page opens, when the album itself doesn't.
        if serviceAlbum?.pageID == nil {
            serviceAlbum?.pageID = missing.lazy.compactMap(\.track.albumId).first { $0.hasPrefix("ext-") }
        }
        let twins = AllstarrAlbumTwins(
            serviceAlbum: serviceAlbum, missingSongs: missing,
            couldBe: answer.couldBe?.compactMap { $0.value?.twin(connection: connection) } ?? []
        )
        return twins.serviceAlbum == nil && twins.couldBe.isEmpty ? nil : twins
    }

    private struct Answer: Decodable {
        let serviceAlbum: Lossy<Ref>?
        let missingSongs: [Lossy<BatchTrack>]?
        let couldBe: [Lossy<Ref>]?
    }

    private struct Ref: Decodable {
        let id: String
        let title: String
        let artwork: BatchTrack.Artwork?
        let provider: BatchTrack.Provider?
        let year: Int?
        let songCount: Int?
        let reason: String?
        let libraryId: String?
        let aliases: [String]?

        func twin(connection: JellyfinConnection) -> Twin? {
            guard !id.isEmpty, !title.isEmpty else { return nil }
            // The page opens by the media server's id, else the older service id, as search's albums do.
            return Twin(
                id: id, pageID: libraryId ?? aliases?.first { $0.hasPrefix("ext-") }, title: title,
                artworkURL: connection.allstarrResourceURL(artwork?.url),
                provider: provider.map {
                    AllstarrProvider(
                        id: $0.id, name: $0.name, iconURL: connection.allstarrResourceURL($0.iconUrl),
                        glyphURL: connection.allstarrResourceURL($0.glyphUrl))
                },
                year: year, songCount: songCount, reason: reason?.isEmpty == false ? reason : nil
            )
        }
    }

    /// An entry this build can't read is left out instead of failing the answer.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }
}

extension AllstarrService {
    /// The service albums a library album is or could be, or nil where the server doesn't say: an older server, a
    /// service album, nothing found, or a service too slow to answer. The server asks the services for up to
    /// 2.5 s, so this belongs after the page is up.
    public func albumTwins(libraryAlbumID: String) async throws -> AllstarrAlbumTwins? {
        guard supports(.albumTwins), !libraryAlbumID.hasPrefix("ext-") else { return nil }
        var request = URLRequest(
            url: try connection.url(path: ["allstarr", "v1", "albums", libraryAlbumID], query: []))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let data = try await readData(for: request, session: tracksSession)
            return try AllstarrAlbumTwins.decode(data, connection: connection)
        } catch AllstarrServiceError.notFound {
            return nil
        }
    }
}
