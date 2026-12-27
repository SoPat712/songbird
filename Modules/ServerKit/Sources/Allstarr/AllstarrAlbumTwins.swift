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
        /// False for a service allstarr is resting after failures: listed so the sources don't change from one
        /// visit to the next, but not offered.
        public var isAvailable = true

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
    /// The other ids the server knows each missing song by, under the id the song is played by.
    public var missingSongAliases: [String: [String]]
    /// Service albums of the same title and artist that nothing proves, or several proven editions on one service.
    public var couldBe: [Twin]
    /// Every service the album was recognized on, in the listener's search order (`versions`), without the
    /// library's own album. Older servers send only `serviceAlbum`, which then stands alone.
    public var versions: [Twin]
    /// Set when the album read was a service's: the library album it is. Its page is the whole album, and the
    /// service's page offers it.
    public var libraryAlbum: Twin?

    /// Whether at least one service is known to have this very album.
    public var isRecognized: Bool { serviceAlbum != nil || !versions.isEmpty }

    public init(
        serviceAlbum: Twin? = nil, missingSongs: [LibraryTrack] = [], missingSongAliases: [String: [String]] = [:],
        couldBe: [Twin] = [], versions: [Twin] = [], libraryAlbum: Twin? = nil
    ) {
        self.serviceAlbum = serviceAlbum
        self.missingSongs = missingSongs
        self.missingSongAliases = missingSongAliases
        self.couldBe = couldBe
        self.versions = versions
        self.libraryAlbum = libraryAlbum
    }

    /// The missing songs that aren't among an album's `own`, under any id either goes by. The library's copy of a song
    /// from its single comes by the library's id here, and by its recording's in the album's own list.
    public func songsMissing(from own: [LibraryTrack]) -> [LibraryTrack] {
        guard serviceAlbum != nil, !missingSongs.isEmpty else { return [] }
        let ids = Set(own.map { Self.sharedID($0.id) })
        return missingSongs.filter { song in
            !([song.id] + (missingSongAliases[song.id] ?? [])).contains { ids.contains(Self.sharedID($0)) }
        }
    }

    /// allstarr writes one recording's id in two ways: `trk_` and 32 digits, and with dashes in an id of the older kind.
    private static func sharedID(_ id: String) -> String {
        for prefix in ["trk_", "ext-allstarr-song-"] where id.hasPrefix(prefix) {
            let digits = id.dropFirst(prefix.count).replacing("-", with: "").lowercased()
            if digits.count == 32, digits.allSatisfy(\.isHexDigit) { return digits }
        }
        return id
    }

    /// The services the album opens on, one per service: the server's list, or the proven album alone. Services are
    /// told apart by id, since an extension can carry the same name as a built-in service.
    public var serviceSources: [Twin] {
        var seen: Set<String> = []
        let listed = versions.isEmpty ? [serviceAlbum].compactMap { $0 } : versions
        return listed.filter { twin in
            guard twin.pageID != nil else { return false }
            return seen.insert(twin.provider?.id ?? twin.id).inserted
        }
    }

    /// Reads `GET /allstarr/v1/albums/{id}`; nil when it names no other source. `serviceAlbumID` is the id a
    /// service's album was read by, nil for a library album.
    static func decode(
        _ data: Data, connection: JellyfinConnection, serviceAlbumID: String? = nil
    ) throws -> AllstarrAlbumTwins? {
        let decoder = JSONDecoder()
        // Songs carry ISO-8601 lastPlayedAt strings, which the default numeric dates reject.
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        let answer = try decoder.decode(Answer.self, from: data)
        if let serviceAlbumID {
            // A service's album has sources to pick from only when it is one of the library's.
            let versions = answer.versions?.compactMap(\.value) ?? []
            guard let library = versions.first(where: { $0.libraryId != nil })?.twin(connection: connection) else {
                return nil
            }
            let services = versions.filter { $0.libraryId == nil }.compactMap { version in
                var twin = version.twin(connection: connection)
                // The page knows its album by the id it was opened with, which can be another of the album's ids.
                if version.current { twin?.pageID = serviceAlbumID }
                return twin
            }
            return AllstarrAlbumTwins(versions: services, libraryAlbum: library)
        }
        let missingRows = answer.missingSongs?.compactMap(\.value) ?? []
        let missing = missingRows.map {
            LibraryTrack(
                track: $0.playable(connection: connection), playCount: $0.playCount ?? 0, isFavorite: $0.saved,
                isExplicit: $0.explicit)
        }
        let aliases = zip(missing, missingRows).map { song, row in
            (song.id, [row.id, row.canonicalRecordingId].compactMap(\.self) + row.aliases)
        }
        var serviceAlbum = answer.serviceAlbum?.value.flatMap { $0.twin(connection: connection) }
        // The missing songs name the album by an id its page opens, when the album itself doesn't.
        if serviceAlbum?.pageID == nil {
            serviceAlbum?.pageID = missing.lazy.compactMap(\.track.albumId).first { $0.hasPrefix("ext-") }
        }
        let versions =
            answer.versions?.compactMap(\.value).filter { !$0.current }
            .compactMap { $0.twin(connection: connection) } ?? []
        let twins = AllstarrAlbumTwins(
            serviceAlbum: serviceAlbum, missingSongs: missing,
            missingSongAliases: Dictionary(aliases, uniquingKeysWith: { $0 + $1 }),
            couldBe: answer.couldBe?.compactMap { $0.value?.twin(connection: connection) } ?? [],
            versions: versions
        )
        return twins.serviceAlbum == nil && twins.couldBe.isEmpty && twins.versions.isEmpty ? nil : twins
    }

    private struct Answer: Decodable {
        let serviceAlbum: Lossy<Ref>?
        let missingSongs: [Lossy<BatchTrack>]?
        let couldBe: [Lossy<Ref>]?
        let versions: [Lossy<Ref>]?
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
        /// Absent on older servers and on the usual entry, so both read as their usual value.
        let current: Bool
        let available: Bool

        private enum CodingKeys: String, CodingKey {
            case id, title, artwork, provider, year, songCount, reason, libraryId, aliases, current, available
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            title = try container.decode(String.self, forKey: .title)
            artwork = try container.decodeIfPresent(BatchTrack.Artwork.self, forKey: .artwork)
            provider = try container.decodeIfPresent(BatchTrack.Provider.self, forKey: .provider)
            year = try container.decodeIfPresent(Int.self, forKey: .year)
            songCount = try container.decodeIfPresent(Int.self, forKey: .songCount)
            reason = try container.decodeIfPresent(String.self, forKey: .reason)
            libraryId = try container.decodeIfPresent(String.self, forKey: .libraryId)
            aliases = try container.decodeIfPresent([String].self, forKey: .aliases)
            current = try container.decodeIfPresent(Bool.self, forKey: .current) ?? false
            available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? true
        }

        func twin(connection: JellyfinConnection) -> Twin? {
            guard !id.isEmpty, !title.isEmpty else { return nil }
            // The page opens by the media server's id, else the older service id, as search's albums do.
            var twin = Twin(
                id: id, pageID: libraryId ?? aliases?.first { $0.hasPrefix("ext-") }, title: title,
                artworkURL: connection.allstarrResourceURL(artwork?.url),
                provider: provider.map {
                    AllstarrProvider(
                        id: $0.id, name: $0.name, iconURL: connection.allstarrResourceURL($0.iconUrl),
                        glyphURL: connection.allstarrResourceURL($0.glyphUrl))
                },
                year: year, songCount: songCount, reason: reason?.isEmpty == false ? reason : nil
            )
            twin.isAvailable = available
            return twin
        }
    }

    /// An entry this build can't read is left out instead of failing the answer.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }
}

extension AllstarrService {
    /// The service albums a library album is or could be, or the library album a service's album is. Nil where the
    /// server doesn't say: an older server, a service's album that isn't in the library, nothing found, or a service
    /// too slow to answer. The server asks the services for up to 2.5 s, so this belongs after the page is up.
    public func albumTwins(albumID: String) async throws -> AllstarrAlbumTwins? {
        let isService = albumID.hasPrefix("ext-")
        guard supports(isService ? .albumVersions : .albumTwins) else { return nil }
        var request = URLRequest(url: try connection.url(path: ["allstarr", "v1", "albums", albumID], query: []))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let data = try await readData(for: request, session: tracksSession)
            return try AllstarrAlbumTwins.decode(
                data, connection: connection, serviceAlbumID: isService ? albumID : nil)
        } catch AllstarrServiceError.notFound {
            return nil
        }
    }
}
