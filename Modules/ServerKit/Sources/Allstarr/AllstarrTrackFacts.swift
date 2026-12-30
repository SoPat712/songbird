import Foundation
import SongbirdModels

/// Per-song facts (`GET /allstarr/v1/tracks/facts?ids=`): each song's saved, keep, match, lyrics and
/// listening state, without its names, artists, album and artwork, which the rows already have. (Whole tracks carry
/// the same facts but measured two to five times slower; see `readsFactsFromTracks`.)
///
/// The app keeps the ids it plays and browses by (the library's own and the older `ext-` ones); the server answers
/// with its own `trk_` ids and lists the others as aliases, so each asked id is matched to the track that names it.
enum AllstarrTrackFacts {
    /// `whole` reads the songs as whole tracks instead (`GET /allstarr/v1/tracks`), for comparing the two.
    static func request(for ids: [String], whole: Bool = false, connection: JellyfinConnection) throws -> URLRequest {
        var request = URLRequest(
            url: try connection.url(
                path: ["allstarr", "v1", "tracks"] + (whole ? [] : ["facts"]),
                query: [URLQueryItem(name: "ids", value: ids.joined(separator: ","))]
            ))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Facts keyed by the ids that were asked. An id the server doesn't know, or whose track this build can't read,
    /// is left out.
    static func values(
        from data: Data, asked ids: [String], connection: JellyfinConnection
    ) throws -> [String: ItemFacts] {
        let decoder = JSONDecoder()
        // allstarr's tracks carry ISO-8601 dates, as in the Now Playing batch.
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
        // `-SongbirdDebugFactsTrace`: how many asked ids an answer named. A library song whose track comes back
        // without its library id is answered and still matches nothing.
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

    /// The parts of a library file nothing can read, which the server finds after a play.
    private struct FileDamage: Decodable {
        let ranges: [DamagedRange]

        var parts: [ClosedRange<TimeInterval>] { ranges.compactMap(\.part) }
    }

    private struct DamagedRange: Decodable {
        let startMs: Int
        let endMs: Int

        var part: ClosedRange<TimeInterval>? {
            guard startMs >= 0, endMs > startMs else { return nil }
            return Double(startMs) / 1_000...Double(endMs) / 1_000
        }
    }

    /// The facts on an allstarr track, and nothing else of it, so the whole track and the facts-only answer both read.
    private struct Entry: Decodable {
        let id: String
        let aliases: [String]
        let libraryItemId: String?
        let canonicalRecordingId: String?
        let onlyAtProvider: AllstarrFlag?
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
        let fileDamage: FileDamage?

        func facts(id: String, connection: JellyfinConnection) -> ItemFacts {
            var facts = ItemFacts(
                id: id, isExternal: isExternal, canonicalRecordingId: canonicalRecordingId, isrc: externalIds?["isrc"],
                provider: provider.map {
                    AllstarrProvider(
                        id: $0.id, name: $0.name, iconURL: connection.allstarrResourceURL($0.iconUrl),
                        glyphURL: connection.allstarrResourceURL($0.glyphUrl)
                    )
                },
                // The codec names the sound ("AAC", "ALAC"), as the retired API's details did; a container such as m4a
                // says less.
                audio: format.map {
                    AllstarrAudioFacts(
                        codec: $0.codec ?? $0.container, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate,
                        bitrate: $0.bitrate
                    )
                }, explicit: explicit, saved: saved,
                keep: .init(state: AllstarrKeepState(rawValue: keep.state) ?? .none, progress: keep.progress),
                match: match.map { .init(state: $0.state, confidence: $0.confidence, authority: $0.authority) },
                lyrics: .init(
                    available: lyrics.available, format: lyrics.format.flatMap(AllstarrLyricsFormat.init(rawValue:)),
                    source: lyrics.source
                ),
                playCount: playCount, lastPlayedAt: lastPlayedAt,
                damagedParts: fileDamage?.parts ?? []
            )
            facts.isOnlyAtProvider = onlyAtProvider?.isSet == true
            return facts
        }
    }
}

/// A field that is true or left out.
struct AllstarrFlag: Decodable {
    let isSet: Bool

    init(from decoder: any Decoder) throws { isSet = try decoder.singleValueContainer().decode(Bool.self) }
}

extension AllstarrService {
    /// Whether per-song facts can be read: from a server with the facts-only read (`tracksFacts`); without it songs
    /// have no facts, as on a plain server. Whole tracks are not used for this: they cost two to
    /// five times the facts-only read's server time and seven times the bytes, and this is the call every row of
    /// every list makes.
    nonisolated var readsFactsFromTracks: Bool {
        #if DEBUG
        // `-SongbirdDebugFactsWholeTracks`: whole tracks, for comparing the two reads on one build.
        if Self.readsFactsFromWholeTracks { return supports(.tracks) }
        #endif
        return supports(.tracksFacts)
    }

    #if DEBUG
    private static let readsFactsFromWholeTracks = ProcessInfo.processInfo.arguments.contains(
        "-SongbirdDebugFactsWholeTracks")
    #else
    private static let readsFactsFromWholeTracks = false
    #endif

    /// The facts of `ids`, or nil when the read failed or was refused (one id the server can't read fails all of
    /// them); the songs are asked for again next time.
    nonisolated func trackFacts(for ids: [String], session: URLSession) async -> [String: ItemFacts]? {
        do {
            let request = try AllstarrTrackFacts.request(
                for: ids, whole: Self.readsFactsFromWholeTracks, connection: connection
            )
            let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try AllstarrTrackFacts.values(from: data, asked: ids, connection: connection)
        } catch {
            return nil
        }
    }
}
