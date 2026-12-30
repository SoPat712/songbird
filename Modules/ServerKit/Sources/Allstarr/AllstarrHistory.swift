import Foundation
import SongbirdModels

/// The listener's allstarr history, including library, streaming and imported plays.
public struct AllstarrHistory: Sendable {
    private let connection: JellyfinConnection
    private let client: AllstarrJSONClient

    /// Nil unless this is an allstarr connection advertising its history as light rows. Its whole history embeds a
    /// whole track in every play and took 254 ms for fifty plays (measured on a real library), so the app
    /// reads only the rows Allstarr added for this.
    public init?(connection: JellyfinConnection, capabilities: AllstarrCapabilities?, session: URLSession = .api) {
        guard connection.isAllstarr, capabilities?.supports(.historyRows) == true else { return nil }
        self.connection = connection
        client = AllstarrJSONClient(connection: connection, session: session)
    }

    /// Reads newest listens first, with an opaque cursor for the next page. Limits must be within 1...200.
    public func recentPlays(
        limit: Int = 50, before: String? = nil
    ) async throws -> (plays: [AllstarrPlay], next: String?) {
        guard (1...200).contains(limit) else {
            throw AllstarrServiceError.invalidRequest("History limit must be within 1...200")
        }
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        let answer = try await client.get(
            "allstarr/v1/me/history/rows", query: query, as: AllstarrHistoryRowsAnswer.self)
        return (answer.plays.map { $0.play(connection: connection) }, answer.next)
    }
}

/// allstarr's light history rows. A play names its song, artists and album by allstarr's ids and, beside them, by the
/// ids the app plays and opens pages by: the media server's for something in the library, the older `ext-` id for
/// something on a service. A play whose song can't be found any more has names only.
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
            case trackId, aliases, libraryItemId, title, artists, album, durationMs, artwork, playedAt, isExternal,
                provider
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
                artists: artists.credits,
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

/// The listener's history import jobs, using the server's original format and state values.
public struct AllstarrHistoryImports: Sendable {
    private let client: AllstarrJSONClient
    /// Whether this connection also offers checking unmatched plays again.
    public let supportsRecheck: Bool

    /// Nil unless allstarr advertises history imports.
    public init?(connection: JellyfinConnection, capabilities: AllstarrCapabilities?, session: URLSession = .api) {
        guard connection.isAllstarr, capabilities?.supports(.historyImports) == true else { return nil }
        client = AllstarrJSONClient(connection: connection, session: session)
        supportsRecheck = capabilities?.supports(.historyRecheck) == true
    }

    /// Reads all imports, accepting incomplete records without losing the list.
    public func imports() async throws -> [AllstarrHistoryImport] {
        try await client.get("allstarr/v1/me/history/imports", as: AllstarrHistoryImportsAnswer.self).imports
    }

    /// Checks unmatched plays again and reads the server's result.
    public func recheck() async throws -> AllstarrHistoryRecheck? {
        guard supportsRecheck else { return nil }
        // allstarr's contract (getMyHistoryRecheck) declares this route as a GET. Its answer embeds up to 200
        // examples, each with its whole track, which cost 0.3 s; the app reads the four counts only, so it asks for
        // none (`examples=false`, Allstarr 132bf504).
        return try await client.get(
            "allstarr/v1/me/history/imports/recheck", query: [URLQueryItem(name: "examples", value: "false")],
            as: AllstarrHistoryRecheck.self
        )
    }
}

/// One import's status. Missing fields stay unknown rather than becoming invented counts or dates.
public struct AllstarrHistoryImport: Decodable, Hashable, Sendable {
    public let importId: String?
    public let displayFileName: String?
    public let format: String?
    /// What the server calls the service the file came from; nil from a server that sends only the format.
    public let sourceName: String?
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
        sourceName = fields.text("sourceName")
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
