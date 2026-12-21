import Foundation
import SongbirdModels

/// A song a lyrics service found for a lyric line: one result of
/// `GET /allstarr/v1/search/lyrics/services`.
public struct ServiceLyricHit: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    /// The matching line, or the service's snippet around it.
    public var text: String
    /// UTF-16 ranges within `text`, as in the library's own lyric matches.
    public var highlights: [NSRange]
    /// The lyrics service that found the song.
    public var provider: AllstarrProvider
    /// Where the matched song plays from: a streaming service, or nil for a library copy or no match.
    public var source: AllstarrProvider?
    /// The song to play, a library copy where the listener has one. Nil when allstarr matched nothing playable;
    /// then only the title and artist are known.
    public var track: PlayableTrack?
    /// Every id the matched song answers to, to tell it from a song already among the library's own matches.
    public var trackIDs: Set<String>
    /// The song to play is still being looked for: this is the first of the search's two answers.
    public var isMatching: Bool
    /// The cover the lyrics service found for the song, there from the first answer on, before a song to play is.
    public var artworkURL: URL?

    /// The cover the row shows: the service's own while it has one, so it doesn't change to the matched song's
    /// address under the listener's eyes when the second answer comes.
    public var cover: URL? { artworkURL ?? track?.artworkURL }

    public init(
        id: String, title: String, artist: String, text: String, highlights: [NSRange], provider: AllstarrProvider,
        source: AllstarrProvider? = nil, track: PlayableTrack?, trackIDs: Set<String>, isMatching: Bool = false,
        artworkURL: URL? = nil
    ) {
        self.artworkURL = artworkURL
        self.id = id
        self.title = title
        self.artist = artist
        self.text = text
        self.highlights = highlights
        self.provider = provider
        self.source = source
        self.track = track
        self.trackIDs = trackIDs
        self.isMatching = isMatching
    }
}

/// What the lyrics services found, and which of them didn't answer.
public struct ServiceLyricSearch: Hashable, Sendable {
    public var hits: [ServiceLyricHit]
    /// Names of services that were asked and failed or were too slow.
    public var unavailable: [String]

    public init(hits: [ServiceLyricHit] = [], unavailable: [String] = []) {
        self.hits = hits
        self.unavailable = unavailable
    }

    /// The service hits that aren't already among the library's own matches: the same song has the same id in both
    /// searches, and a service hit for a library song carries the library copy.
    public func excluding(_ library: [LyricSearchHit]) -> [ServiceLyricHit] { hits.excluding(library) }

    /// Whether some song's match is still to come, so the search is worth asking again.
    public var hasPending: Bool { hits.contains(where: \.isMatching) }

    /// An answer once no better one can be had: nothing is being looked for any more, and a song without a match
    /// is known by its title and artist only.
    public var settled: ServiceLyricSearch {
        var copy = self
        for index in copy.hits.indices { copy.hits[index].isMatching = false }
        return copy
    }
}

extension [ServiceLyricHit] {
    /// The hits that aren't the same song as one of these library matches: one that shares an id with a match, or
    /// its title and artist. The name is what tells a hit with no ids (its song still being looked for, or matched
    /// to nothing), and a service's own copy of a song the library's match already shows.
    public func excluding(_ library: [LyricSearchHit]) -> [ServiceLyricHit] {
        let shown = Set(library.map(\.itemId))
        let named = Set(library.map { ServiceLyricHit.name($0.title, $0.artist) })
        return filter { hit in
            hit.trackIDs.isDisjoint(with: shown) && !named.contains(ServiceLyricHit.name(hit.title, hit.artist))
        }
    }
}

extension ServiceLyricHit {
    static func name(_ title: String, _ artist: String) -> String {
        [title, artist].map {
            $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.joined(separator: "\u{1F}")
    }
}

extension AllstarrService {
    /// Songs that lyrics services (NetEase, QQ Music) find for a lyric line, or nil when the server has no such
    /// search. It takes one to three seconds, so it is asked beside the stored-lyrics search and its group fills in
    /// under the library's own.
    ///
    /// Most of that time is finding what each song plays. A server with the two-answer search gives the songs
    /// alone first (`resolvesTracks: false`, about as fast as the services answer); the same search asked again
    /// in full then only does the matching, and returns the same songs in the same order.
    public func searchLyricsAtServices(
        _ q: String, limit: Int = 10, resolvesTracks: Bool = true, session: URLSession = .api
    ) async throws -> ServiceLyricSearch? {
        guard supports(.lyricsSearchServices), resolvesTracks || supports(.lyricsSearchServicesResolve) else {
            return nil
        }
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...200).contains(q.count), (1...20).contains(limit) else {
            throw AllstarrServiceError.invalidRequest("Lyrics queries require 2–200 characters and a limit of 1–20.")
        }
        try Task.checkCancellation()
        var request = URLRequest(
            url: try connection.url(
                path: ["allstarr", "v1", "search", "lyrics", "services"],
                query: [URLQueryItem(name: "q", value: q), URLQueryItem(name: "limit", value: String(limit))]
                    + (resolvesTracks ? [] : [URLQueryItem(name: "resolve", value: "false")])
            ))
        request.timeoutInterval = 20
        // The same question is asked again while songs are still being matched; a kept answer would never change.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard response.statusCode == 200 else {
            throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
        return try ServiceLyricSearch(response: data, connection: connection, isMatching: !resolvesTracks)
    }
}

extension ServiceLyricSearch {
    init(response data: Data, connection: JellyfinConnection, isMatching: Bool = false) throws {
        let decoder = JSONDecoder()
        // allstarr's tracks carry ISO-8601 dates, as in the Now Playing batch.
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        let body = try decoder.decode(Response.self, from: data)
        // The server says which answer this is (`resolved`); the question asked stands in when it doesn't.
        let answerIsMatching = body.resolved.map { !$0 } ?? isMatching
        var seen: Set<String> = []
        var named: [String: Int] = [:]
        hits = body.results.compactMap { result -> ServiceLyricHit? in
            let track = result.track
            // Each hit says where its own lookup stands: "pending" is one not looked up yet, or cut off by the
            // server's time limit, and worth asking for again; "none" was looked up and plays nothing.
            let isMatching = track == nil && (result.matchState.map { $0 == "pending" } ?? answerIsMatching)
            // A hit keeps one id through both answers (the second only adds what it plays), so its row stays in
            // place: the service, title and artist, numbered where a service found the same song twice.
            let name = [result.provider.id, result.title, result.artist].joined(separator: "\u{1F}")
            let occurrence = named[name, default: 0]
            named[name] = occurrence + 1
            // The same song matched twice is one row; before the songs are matched, nothing tells two apart.
            let key = [result.provider.id, track?.id ?? "", result.title, result.artist].joined(separator: "\u{1F}")
            guard isMatching || seen.insert(key).inserted else { return nil }
            let length = result.line.text.utf16.count
            return ServiceLyricHit(
                id: occurrence == 0 ? name : "\(name)\u{1F}\(occurrence)",
                title: result.title, artist: result.artist, text: result.line.text,
                // A range past the line's end would trap in the highlighter.
                highlights: result.highlights.compactMap { highlight -> NSRange? in
                    guard highlight.start >= 0, highlight.length > 0, highlight.start + highlight.length <= length
                    else {
                        return nil
                    }
                    return NSRange(location: highlight.start, length: highlight.length)
                },
                provider: AllstarrProvider(
                    id: result.provider.id, name: result.provider.name,
                    iconURL: connection.allstarrResourceURL(result.provider.iconUrl),
                    glyphURL: connection.allstarrResourceURL(result.provider.glyphUrl)
                ),
                source: track?.provider.map {
                    AllstarrProvider(
                        id: $0.id, name: $0.name, iconURL: connection.allstarrResourceURL($0.iconUrl),
                        glyphURL: connection.allstarrResourceURL($0.glyphUrl)
                    )
                },
                track: track?.playable(connection: connection),
                trackIDs: track.map { Set([$0.id] + $0.aliases + [$0.libraryItemId].compactMap { $0 }) } ?? [],
                isMatching: isMatching,
                artworkURL: Self.cover(result.artwork?.url, connection: connection)
            )
        }
        unavailable = body.providers.filter { $0.state == "unavailable" }.map(\.name)
    }

    /// The service cover's address on this server, asked at the size a row and the card draw it.
    static func cover(_ path: String?, connection: JellyfinConnection) -> URL? {
        guard let url = connection.allstarrResourceURL(path),
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        var items = components.queryItems ?? []
        if !items.contains(where: { $0.name == "w" }) { items.append(URLQueryItem(name: "w", value: "300")) }
        components.queryItems = items
        return components.url
    }

    private struct Response: Decodable {
        /// The cover a lyrics service found for a hit.
        struct Artwork: Decodable { let url: String? }
        enum ArtworkKey: String, CodingKey { case artwork }

        struct Hit: Decodable {
            struct Line: Decodable { let text: String }
            struct Highlight: Decodable {
                let start: Int
                let length: Int
            }

            let title: String
            let artist: String
            let line: Line
            let highlights: [Highlight]
            let provider: BatchTrack.Provider
            let track: BatchTrack?
            let matchState: String?
            let artwork: Artwork?

            enum CodingKeys: String, CodingKey { case title, artist, line, highlights, provider, track, matchState }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                title = try container.decode(String.self, forKey: .title)
                artist = try container.decode(String.self, forKey: .artist)
                line = try container.decode(Line.self, forKey: .line)
                highlights = (try? container.decode([Highlight].self, forKey: .highlights)) ?? []
                provider = try container.decode(BatchTrack.Provider.self, forKey: .provider)
                // A song allstarr couldn't match is null; one this build can't read is shown the same way, by its
                // title and artist, instead of losing every other hit with it.
                track = try? container.decodeIfPresent(BatchTrack.self, forKey: .track)
                matchState = try? container.decodeIfPresent(String.self, forKey: .matchState)
                artwork = try? decoder.container(keyedBy: ArtworkKey.self).decodeIfPresent(
                    Artwork.self, forKey: .artwork)
            }
        }

        struct Provider: Decodable {
            let id: String
            let name: String
            let state: String
        }

        let results: [Hit]
        let providers: [Provider]
        let resolved: Bool?
    }
}
