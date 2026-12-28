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
        /// How the two are known to be one album; nil where nothing says so.
        public var basis: Basis?
        /// Up to three songs only the library's album has, and only this one: what a person compares them by.
        public var onlyHere: [Difference] = []
        public var onlyThere: [Difference] = []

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

    public enum Basis: String, Hashable, Sendable, Decodable {
        /// Their songs, by recording or by title, version and length.
        case songs, titles
        /// A person's answer.
        case fix
    }

    /// A song only one of two compared albums has. One title with two lengths is a song on either side.
    public struct Difference: Hashable, Sendable, Decodable {
        public var title: String
        public var durationMs: Int?

        public init(title: String, durationMs: Int? = nil) {
            self.title = title
            self.durationMs = durationMs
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
    /// Set when the album read was a service's: library albums of its title and artist that nothing proves it to be.
    public var libraryCouldBe: [Twin]
    /// Set when the album read was a service's that isn't in the library and other services were found to have it too:
    /// `versions` then holds each service's release, the one that was read among them.
    public var joinsServices = false
    /// The server is still asking the services where else the album is: a later read can say more.
    public var isPending = false

    /// Whether at least one service is known to have this very album.
    public var isRecognized: Bool { serviceAlbum != nil || !versions.isEmpty }

    /// Whether several services are known to have the album, in the library or not: the songs streamed for it are then
    /// no one service's. One service reached two ways goes by one name and is one.
    public var isOnSeveralServices: Bool {
        joinsServices || libraryAlbum == nil && hasSeveralServices
    }

    /// The same for the listed services alone, also of a service's album that is one of the library's.
    public var hasSeveralServices: Bool {
        Set(serviceSources.map { $0.provider?.name.lowercased() ?? $0.id }).count > 1
    }

    /// Whether the album read was a service's that is in other places too: on other services or in the library.
    public var hasOtherSources: Bool { joinsServices || libraryAlbum != nil }

    public init(
        serviceAlbum: Twin? = nil, missingSongs: [LibraryTrack] = [], missingSongAliases: [String: [String]] = [:],
        couldBe: [Twin] = [], versions: [Twin] = [], libraryAlbum: Twin? = nil, libraryCouldBe: [Twin] = []
    ) {
        self.serviceAlbum = serviceAlbum
        self.missingSongs = missingSongs
        self.missingSongAliases = missingSongAliases
        self.couldBe = couldBe
        self.versions = versions
        self.libraryAlbum = libraryAlbum
        self.libraryCouldBe = libraryCouldBe
    }

    /// What a search already knows of a service's album: the other services it found the same album on. The album's page
    /// opens as the joined album with it, where it would name one service until the server has looked again. Nil for an
    /// album only one service has, and for one the library has too: that one has a page of its own.
    public init?(
        searched source: SearchResultSource, album: AlbumSummary, provider: (SearchResultSource) -> AllstarrProvider
    ) {
        let isInLibrary = source.alsoOn.contains { service in
            service.itemID.map { !$0.hasPrefix("ext-") && !$0.hasPrefix("alb_") } ?? false
        }
        guard album.id.hasPrefix("ext-"), !source.alsoOn.isEmpty, !isInLibrary else { return nil }
        var names: Set<String> = []
        let versions = ([source] + source.alsoOn).enumerated().compactMap { index, service -> Twin? in
            let provider = provider(service)
            // One service reached two ways is one service to the listener, as in Search's own line.
            guard names.insert(provider.name.lowercased()).inserted else { return nil }
            // allstarr's own ids open no page.
            let pageID = index == 0 ? album.id : service.itemID.flatMap { $0.hasPrefix("ext-") ? $0 : nil }
            return Twin(
                id: pageID ?? service.id, pageID: pageID, title: album.title, artworkURL: album.artworkURL,
                provider: provider, year: album.year)
        }
        guard versions.count > 1 else { return nil }
        self.init(versions: versions)
        joinsServices = true
        isPending = true
    }

    /// The missing songs that aren't among an album's `own`, under any id either goes by. The library's copy of a song
    /// from its single comes by the library's id here, and by its recording's in the album's own list.
    public func songsMissing(from own: [LibraryTrack]) -> [LibraryTrack] {
        guard serviceAlbum != nil else { return [] }
        return Self.songs(missingSongs, missingFrom: own, aliases: missingSongAliases)
    }

    /// The `songs` an album's `own` list doesn't have. When the services answer in time allstarr joins the missing songs
    /// into that list itself, and can name one by the id of another service than here: then its name and its place on
    /// the album tell that it is there. By ids alone such a song was listed twice.
    public static func songs(
        _ songs: [LibraryTrack], missingFrom own: [LibraryTrack], aliases: [String: [String]] = [:]
    ) -> [LibraryTrack] {
        guard !songs.isEmpty else { return [] }
        let ids = Set(own.map { sharedID($0.id) })
        let places = Set(own.compactMap(AlbumPlace.init))
        return songs.filter { song in
            !([song.id] + (aliases[song.id] ?? [])).contains { ids.contains(sharedID($0)) }
                && AlbumPlace(song).map(places.contains) != true
        }
    }

    /// Where a song stands on its album, and its name without notes like "(feat. …)", which services word differently.
    private struct AlbumPlace: Hashable {
        let disc: Int
        let track: Int
        let name: String

        init?(_ song: LibraryTrack) {
            guard let track = song.track.trackNumber else { return nil }
            let title = song.track.title
            let bare = title.replacing(/\s*[(\[].*?[)\]]/, with: "")
            let name = (bare.isEmpty ? title : bare)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0.isLetter || $0.isNumber }
            guard !name.isEmpty else { return nil }
            self.disc = song.track.discNumber ?? 1
            self.track = track
            self.name = name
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
            let services = versions.filter { $0.libraryId == nil }.compactMap { version in
                var twin = version.twin(connection: connection)
                // The page knows its album by the id it was opened with, which can be another of the album's ids.
                if version.current { twin?.pageID = serviceAlbumID }
                return twin
            }
            guard let library = versions.first(where: { $0.libraryId != nil })?.twin(connection: connection) else {
                let couldBe = answer.couldBe?.compactMap(\.value).filter { $0.libraryId != nil } ?? []
                var twins = AllstarrAlbumTwins(libraryCouldBe: couldBe.compactMap { $0.twin(connection: connection) })
                twins.isPending = answer.versionsPending?.value ?? false
                if services.contains(where: { $0.pageID == serviceAlbumID }) {
                    twins.versions = services
                    twins.joinsServices = twins.serviceSources.count > 1
                }
                // The album alone is no choice.
                if !twins.joinsServices { twins.versions = [] }
                return couldBe.isEmpty && !twins.joinsServices && !twins.isPending ? nil : twins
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
        let versionsPending: Lossy<Bool>?
    }

    /// An album as every answer about albums names it.
    struct Ref: Decodable {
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
        let by: Basis?
        let onlyHere: [Lossy<Difference>]
        let onlyThere: [Lossy<Difference>]

        private enum CodingKeys: String, CodingKey {
            case id, title, artwork, provider, year, songCount, reason, libraryId, aliases, current, available, by,
                onlyHere, onlyThere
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
            // None of these may cost the album when a later server words them differently.
            by = (try? container.decodeIfPresent(Basis.self, forKey: .by)) ?? nil
            onlyHere = (try? container.decodeIfPresent([Lossy<Difference>].self, forKey: .onlyHere)) ?? nil ?? []
            onlyThere = (try? container.decodeIfPresent([Lossy<Difference>].self, forKey: .onlyThere)) ?? nil ?? []
        }

        func twin(connection: JellyfinConnection) -> Twin? {
            guard !id.isEmpty, !title.isEmpty else { return nil }
            for alias in aliases ?? [] { ServiceNames.shared.remember(provider?.name, forItem: alias) }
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
            twin.basis = by
            twin.onlyHere = onlyHere.compactMap(\.value)
            twin.onlyThere = onlyThere.compactMap(\.value)
            return twin
        }
    }

    /// An entry this build can't read is left out instead of failing the answer.
    struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }
}

extension AllstarrService {
    /// The service albums a library album is or could be, or the library album and the other services' releases a
    /// service's album is. Nil where the server doesn't say: an older server, nothing found, or a service too slow to
    /// answer. The server asks the services for up to 2.5 s, so this belongs after the page is up.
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
