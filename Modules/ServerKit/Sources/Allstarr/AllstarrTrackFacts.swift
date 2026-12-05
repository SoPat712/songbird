import Foundation
import SongbirdModels

/// Per-song facts from v2 (`GET /allstarr/v2/tracks/facts?ids=`), in place of v1's item details: each song's saved,
/// keep, match, lyrics and listening state, without its names, artists, album and artwork, which the rows already
/// have. (Whole tracks carry the same facts but measured two to five times slower; see `readsFactsFromTracks`.)
///
/// The app keeps the ids it plays and browses by (the library's own and the older `ext-` ones); the server answers
/// with its own `trk_` ids and lists the others as aliases, so each asked id is matched to the track that names it.
enum AllstarrTrackFacts {
    enum Answer: Sendable {
        case values([String: ItemFacts])
        /// The server refused the request as malformed (one id it can't read fails all hundred).
        case refused
        case failed
    }

    /// `whole` reads the songs as whole tracks instead (`GET /allstarr/v2/tracks`), for comparing the two.
    static func request(for ids: [String], whole: Bool = false, connection: JellyfinConnection) throws -> URLRequest {
        var request = URLRequest(url: try connection.url(
            path: ["allstarr", "v2", "tracks"] + (whole ? [] : ["facts"]),
            query: [URLQueryItem(name: "ids", value: ids.joined(separator: ","))]
        ))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Facts keyed by the ids that were asked. An id the server doesn't know, or whose track this build can't read,
    /// is left out, as v1's `missing` was.
    static func values(from data: Data, asked ids: [String], connection: JellyfinConnection) throws -> [String: ItemFacts] {
        let decoder = JSONDecoder()
        // V2 tracks carry ISO-8601 dates, as in the Now Playing batch.
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        let tracks = try decoder.decode(Response.self, from: data).tracks.compactMap(\.value)
        var named: [String: Entry] = [:]
        for track in tracks {
            // The first track to name an id keeps it: two spellings of one recording come back as one track.
            for id in [track.id] + track.aliases + [track.libraryItemId].compactMap({ $0 }) where named[id] == nil {
                named[id] = track
            }
        }
        var values: [String: ItemFacts] = [:]
        for id in ids {
            if let track = named[id] { values[id] = track.facts(id: id, connection: connection) }
        }
        #if DEBUG
        // `-SongbirdDebugFactsTrace`: how many asked ids an answer named. A library song whose track came back
        // without its library id (Allstarr, fixed 2026-11-19) was answered and still matched nothing.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFactsTrace") {
            print("FACTS asked \(ids.count), tracks \(tracks.count), matched \(values.count)")
        }
        #endif
        return values
    }

    private struct Response: Decodable {
        let tracks: [Lossy]
    }

    private struct Lossy: Decodable {
        let value: Entry?

        init(from decoder: any Decoder) throws {
            value = try? Entry(from: decoder)
        }
    }

    /// The facts on a v2 track, and nothing else of it, so the whole track and the facts-only answer both read.
    private struct Entry: Decodable {
        let id: String
        let aliases: [String]
        let libraryItemId: String?
        let canonicalRecordingId: String?
        let isExternal: Bool
        let provider: BatchTrack.Provider?
        let externalIds: [String: String]?
        let format: BatchTrack.Format?
        let explicit: Bool?
        let saved: Bool
        let playCount: Int?
        let lastPlayedAt: Date?
        let keep: BatchTrack.Keep
        let match: BatchTrack.Match?
        let lyrics: BatchTrack.Availability

        func facts(id: String, connection: JellyfinConnection) -> ItemFacts {
            ItemFacts(
                id: id, isExternal: isExternal, canonicalRecordingId: canonicalRecordingId, isrc: externalIds?["isrc"],
                provider: provider.map {
                    AllstarrProvider(
                        id: $0.id, name: $0.name, iconURL: connection.allstarrResourceURL($0.iconUrl),
                        glyphURL: connection.allstarrResourceURL($0.glyphUrl)
                    )
                },
                // The codec names the sound ("AAC", "ALAC"), as v1's details did; a container such as m4a says less.
                audio: format.map {
                    AllstarrAudioFacts(
                        codec: $0.codec ?? $0.container, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate, bitrate: $0.bitrate
                    )
                }, explicit: explicit, saved: saved,
                keep: .init(state: AllstarrKeepState(rawValue: keep.state) ?? .none, progress: keep.progress),
                match: match.map { .init(state: $0.state, confidence: $0.confidence, authority: $0.authority) },
                lyrics: .init(
                    available: lyrics.available, format: lyrics.format.flatMap(AllstarrLyricsFormat.init(rawValue:)),
                    source: lyrics.source
                ),
                playCount: playCount, lastPlayedAt: lastPlayedAt
            )
        }
    }
}

extension AllstarrService {
    /// Whether per-song facts are read from v2: from a server with the facts-only read (`tracksFacts`). Whole
    /// tracks are not used for this: measured 2026-11-17, they cost two to five times v1's details in server time
    /// and seven times the bytes (Songs page, ten songs: 41 ms and 5.6 kB against 17 ms and 0.7 kB), and this is
    /// the call every row of every list makes.
    nonisolated var readsFactsFromTracks: Bool {
        #if DEBUG
        // `-SongbirdDebugFactsV1`: v1's item details; `-SongbirdDebugFactsWholeTracks`: whole v2 tracks. For
        // comparing the calls on one build.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFactsV1") { return false }
        if Self.readsFactsFromWholeTracks { return supports(.v2Tracks) }
        #endif
        return supports(.v2TracksFacts)
    }

    #if DEBUG
    private static let readsFactsFromWholeTracks = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFactsWholeTracks")
    #else
    private static let readsFactsFromWholeTracks = false
    #endif

    nonisolated func trackFacts(for ids: [String], session: URLSession) async -> AllstarrTrackFacts.Answer {
        do {
            let request = try AllstarrTrackFacts.request(
                for: ids, whole: Self.readsFactsFromWholeTracks, connection: connection
            )
            let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { return .failed }
            switch status {
            case 200: return .values(try AllstarrTrackFacts.values(from: data, asked: ids, connection: connection))
            case 400: return .refused
            default: return .failed
            }
        } catch {
            return .failed
        }
    }
}
