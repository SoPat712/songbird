import SongbirdModels
import Foundation

/// The listener's allstarr history, including library, streaming and imported plays.
public struct AllstarrHistory: Sendable {
    private let connection: JellyfinConnection
    private let client: AllstarrJSONClient
    /// Whether plays are read from v2's light rows. v2's own history embeds a whole track in every play and took
    /// 254 ms for fifty plays where v1 took 20 (Allstarr, a real library, 2026-11-19), so Allstarr added rows.
    private let readsRows: Bool

    /// Nil unless this is an allstarr connection advertising listening history.
    public init?(connection: JellyfinConnection, capabilities: AllstarrCapabilities?, session: URLSession = .api) {
        guard connection.isAllstarr, capabilities?.supports(.history) == true else { return nil }
        self.connection = connection
        client = AllstarrJSONClient(connection: connection, session: session)
        readsRows = capabilities?.supports(.v2HistoryRows) == true && !AllstarrCapabilities.staysOnV1
            && !AllstarrV2Hold.holds(.v2HistoryRows)
    }

    /// Reads newest listens first, with an opaque cursor for the next page. Limits must be within 1...200.
    public func recentPlays(limit: Int = 50, before: String? = nil) async throws -> (plays: [AllstarrPlay], next: String?) {
        guard (1...200).contains(limit) else {
            throw AllstarrServiceError.invalidRequest("History limit must be within 1...200")
        }
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        if readsRows {
            let answer = try await client.get("allstarr/v2/me/history/rows", query: query, as: AllstarrHistoryRowsAnswer.self)
            return (answer.plays.map { $0.play(connection: connection) }, answer.next)
        }
        let answer = try await client.get("allstarr/v1/me/history", query: query, as: AllstarrHistoryAnswer.self)
        return (answer.plays.map { $0.play(connection: connection) }, answer.next)
    }
}

/// v2's light history rows. A play names its song, artists and album by v2's ids and, beside them, by the ids the
/// app plays and opens pages by: the media server's for something in the library, the older `ext-` id for something
/// on a service. A play whose song can't be found any more has names only.
struct AllstarrHistoryRowsAnswer: Decodable, Sendable {
    let plays: [Row]
    let next: String?

    struct Row: Decodable, Sendable {
        let trackId: String?
        let aliases: [String]
        let libraryItemId: String?
        let title: String
        let artists: [BatchTrack.Ref]
        let album: BatchTrack.Ref?
        let durationMs: Int?
        let artwork: BatchTrack.Artwork?
        let playedAt: Date
        let isExternal: Bool
        let provider: String?

        private enum CodingKeys: String, CodingKey {
            case trackId, aliases, libraryItemId, title, artists, album, durationMs, artwork, playedAt, isExternal, provider
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            trackId = try fields.decodeIfPresent(String.self, forKey: .trackId)
            aliases = try fields.decodeIfPresent([String].self, forKey: .aliases) ?? []
            libraryItemId = try fields.decodeIfPresent(String.self, forKey: .libraryItemId)
            title = try fields.decode(String.self, forKey: .title)
            artists = try fields.decodeIfPresent([BatchTrack.Ref].self, forKey: .artists) ?? []
            album = try fields.decodeIfPresent(BatchTrack.Ref.self, forKey: .album)
            durationMs = try fields.decodeIfPresent(Int.self, forKey: .durationMs)
            artwork = try fields.decodeIfPresent(BatchTrack.Artwork.self, forKey: .artwork)
            playedAt = try ServerDateTranscoder().decode(fields.decode(String.self, forKey: .playedAt))
            isExternal = try fields.decodeIfPresent(Bool.self, forKey: .isExternal) ?? false
            provider = try fields.decodeIfPresent(String.self, forKey: .provider)
        }

        func play(connection: JellyfinConnection) -> AllstarrPlay {
            AllstarrPlay(
                itemId: libraryItemId ?? aliases.first(where: { $0.hasPrefix("ext-") }) ?? aliases.first ?? trackId,
                title: title, artist: artists.map(\.name).joined(separator: ", "), artistId: artists.first?.pageID,
                album: album?.name, albumId: album?.pageID, duration: durationMs.map { Double($0) / 1_000 },
                artworkURL: connection.allstarrResourceURL(artwork?.url), playedAt: playedAt,
                isExternal: isExternal, provider: provider, context: nil
            )
        }
    }

    private enum CodingKeys: String, CodingKey { case plays, next }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // A play this build can't read is left out instead of failing the page.
        plays = try fields.decode([Lossy].self, forKey: .plays).compactMap(\.row)
        next = try fields.decodeIfPresent(String.self, forKey: .next)
    }

    private struct Lossy: Decodable {
        let row: Row?

        init(from decoder: any Decoder) throws { row = try? Row(from: decoder) }
    }
}

struct AllstarrHistoryAnswer: Decodable, Sendable {
    let plays: [AllstarrPlayAnswer]
    let next: String?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        guard let plays = fields.list(AllstarrPlayAnswer.self, "plays") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Missing history plays"))
        }
        self.plays = plays
        next = fields.text("next")
    }
}

struct AllstarrPlayAnswer: Decodable, Sendable {
    let itemId: String?
    let title: String
    let artist: String
    let artistId: String?
    let album: String?
    let albumId: String?
    let durationMs: Int?
    let artworkPath: String?
    let playedAt: Date
    let isExternal: Bool
    let provider: String?
    let context: AllstarrPlayContext?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        guard let title = fields.text("title"), let artist = fields.text("artist"),
              let playedAt = fields.moment("playedAt")?.date(in: .gmt) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unreadable history play"))
        }
        self.title = title
        self.artist = artist
        self.playedAt = playedAt
        itemId = fields.text("itemId")
        artistId = fields.text("artistId")
        album = fields.text("album")
        albumId = fields.text("albumId")
        durationMs = fields.integer("durationMs")
        artworkPath = fields.text("artworkUrl")
        isExternal = fields.flag("isExternal") ?? false
        provider = fields.text("provider")
        if let collection = fields.fields("context"), let kindName = collection.text("kind"),
           let kind = AllstarrPlayContext.Kind(rawValue: kindName),
           let id = collection.text("id"), let name = collection.text("name") {
            context = AllstarrPlayContext(kind: kind, id: id, name: name)
        } else {
            context = nil
        }
    }

    func play(connection: JellyfinConnection) -> AllstarrPlay {
        AllstarrPlay(
            itemId: itemId, title: title, artist: artist, artistId: artistId,
            album: album, albumId: albumId, duration: durationMs.map { Double($0) / 1_000 },
            artworkURL: connection.allstarrResourceURL(artworkPath), playedAt: playedAt,
            isExternal: isExternal, provider: provider, context: context
        )
    }
}

/// The listener's history import jobs, using the server's original format and state values.
public struct AllstarrHistoryImports: Sendable {
    private let client: AllstarrJSONClient
    /// Whether this connection also offers checking unmatched plays again.
    public let supportsRecheck: Bool
    private let importsPath: String
    private let rechecksOnV2: Bool

    /// Nil unless allstarr advertises history imports.
    public init?(connection: JellyfinConnection, capabilities: AllstarrCapabilities?, session: URLSession = .api) {
        guard connection.isAllstarr, capabilities?.supports(.historyImports) == true else { return nil }
        client = AllstarrJSONClient(connection: connection, session: session)
        supportsRecheck = capabilities?.supports(.historyRecheck) == true
        importsPath = capabilities?.liveRoute(
            .v2HistoryImports, v2: "allstarr/v2/me/history/imports", v1: "allstarr/v1/me/history/imports"
        ) ?? "allstarr/v1/me/history/imports"
        rechecksOnV2 = capabilities?.liveRoute(.v2HistoryRecheck, v2: "v2", v1: "v1") == "v2"
    }

    /// Reads all imports, accepting incomplete records without losing the list.
    public func imports() async throws -> [AllstarrHistoryImport] {
        try await client.get(importsPath, as: AllstarrHistoryImportsAnswer.self).imports
    }

    /// Checks unmatched plays again and reads the server's result.
    public func recheck() async throws -> AllstarrHistoryRecheck? {
        guard supportsRecheck else { return nil }
        // allstarr's contract (getMyHistoryRecheck) declares this route as a GET. v2's answer embeds up to 200
        // examples, each with its whole track, which made it 0.3 s slower than v1's; the app reads the four counts
        // only, so it asks for none (`examples=false`, Allstarr 132bf504).
        if rechecksOnV2 {
            return try await client.get(
                "allstarr/v2/me/history/imports/recheck", query: [URLQueryItem(name: "examples", value: "false")],
                as: AllstarrHistoryRecheck.self
            )
        }
        return try await client.get("allstarr/v1/me/history/imports/recheck", as: AllstarrHistoryRecheck.self)
    }
}

/// One import's status. Missing fields stay unknown rather than becoming invented counts or dates.
public struct AllstarrHistoryImport: Decodable, Hashable, Sendable {
    public let importId: String?
    public let displayFileName: String?
    public let format: String?
    /// The import's expiry; the server does not supply an import-created date.
    public let expiresAt: Date?
    public let importedRows: Int?
    public let resolvedRows: Int?
    public let state: String?
    public let jobState: String?

    /// Decodes the published import fields leniently, including the nested preview's source format.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        importId = fields.text("importId")
        displayFileName = fields.text("displayFileName")
        format = fields.fields("preview")?.text("format")
        expiresAt = fields.moment("expiresAt")?.date(in: .gmt)
        importedRows = fields.integer("importedRows")
        resolvedRows = fields.integer("resolvedRows")
        state = fields.text("state")
        jobState = fields.text("jobState")
    }
}

struct AllstarrHistoryImportsAnswer: Decodable, Sendable {
    let imports: [AllstarrHistoryImport]

    init(from decoder: any Decoder) throws {
        let values = try decoder.singleValueContainer().decode([Entry].self)
        imports = values.compactMap(\.value)
    }

    private struct Entry: Decodable {
        let value: AllstarrHistoryImport?

        init(from decoder: any Decoder) throws {
            value = try? AllstarrHistoryImport(from: decoder)
        }
    }
}

/// Counts returned by a history recheck, kept in the server's own terms.
public struct AllstarrHistoryRecheck: Decodable, Hashable, Sendable {
    public let songs: Int?
    public let unchecked: Int?
    public let doubtful: Int?
    public let doubtfulPlays: Int?

    /// Reads each result independently so an older server can omit fields.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        songs = fields.integer("songs")
        unchecked = fields.integer("unchecked")
        doubtful = fields.integer("doubtful")
        doubtfulPlays = fields.integer("doubtfulPlays")
    }
}
