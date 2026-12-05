import Foundation
import SongbirdModels

/// The library's lyric search on v2 (`GET /allstarr/v2/search/lyrics`, session feature `lyricsSearch`): v1's hits,
/// each naming its song by a V2Track where v1 gave the item's fields. Held on v1 (`AllstarrV2Hold`) until it times
/// no slower: on 2026-11-19 v2 took 204–227 ms warm against v1's 81–106 (Allstarr, a real library), and Allstarr's
/// 5b9e0ee9 (live since 2026-12-01) makes one media-server read where it made three.
enum AllstarrLyricsSearchV2 {
    static func request(q: String, limit: Int, connection: JellyfinConnection) throws -> URLRequest {
        var request = URLRequest(url: try connection.url(
            path: ["allstarr", "v2", "search", "lyrics"],
            query: [URLQueryItem(name: "q", value: q), URLQueryItem(name: "limit", value: String(limit))]
        ))
        request.timeoutInterval = 20
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// The hits in the server's order (best first). A hit whose track this build can't read is left out alone.
    static func hits(from data: Data, connection: JellyfinConnection) throws -> [LyricSearchHit] {
        let decoder = JSONDecoder()
        // V2 tracks carry ISO-8601 dates, as in the Now Playing batch.
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        return try decoder.decode(Response.self, from: data).results.compactMap { $0.hit(connection: connection) }
    }

    private struct Response: Decodable {
        struct Hit: Decodable {
            struct Line: Decodable {
                let text: String
                let startMs: Int64?
                let endMs: Int64?
                let before: String?
                let after: String?
                let synced: Bool?
            }
            struct Highlight: Decodable { let start: Int; let length: Int }
            struct Source: Decodable { let id: String; let name: String }

            let track: BatchTrack?
            let line: Line
            let highlights: [Highlight]
            let score: Double
            let source: Source

            enum CodingKeys: String, CodingKey { case track, line, highlights, score, source }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                track = try? container.decode(BatchTrack.self, forKey: .track)
                line = try container.decode(Line.self, forKey: .line)
                highlights = (try? container.decode([Highlight].self, forKey: .highlights)) ?? []
                score = try container.decode(Double.self, forKey: .score)
                source = try container.decode(Source.self, forKey: .source)
            }

            func hit(connection: JellyfinConnection) -> LyricSearchHit? {
                guard let track else { return nil }
                // The id, artist and album the pages open by, as for every v2 song (`BatchTrack.playable`).
                let song = track.playable(connection: connection)
                let length = line.text.utf16.count
                return LyricSearchHit(
                    itemId: song.id, title: track.title, artist: song.artist, album: song.album, albumId: song.albumId,
                    isExternal: track.isExternal, text: line.text, startMs: line.startMs, endMs: line.endMs,
                    before: line.before, after: line.after, synced: line.synced,
                    // A range past the line's end would trap in the highlighter.
                    highlights: highlights.compactMap { highlight -> NSRange? in
                        guard highlight.start >= 0, highlight.length >= 0, highlight.start <= length,
                              highlight.length <= length - highlight.start else { return nil }
                        return NSRange(location: highlight.start, length: highlight.length)
                    },
                    score: score, source: .init(id: source.id, name: source.name)
                )
            }
        }

        let results: [Hit]
    }
}
