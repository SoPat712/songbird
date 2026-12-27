#if DEBUG
import Foundation
import ServerKit
import SongbirdModels

/// Runs a list of searches through the same model and the same rules as the Search tab and prints what the tab would
/// show, one line of JSON a search, so that hundreds of real answers can be checked for right and wrong.
/// `-SongbirdDebugSearchAudit <file>` with the route `search`: one search on each line of the file.
@MainActor
enum SearchAudit {
    private struct Row: Encodable {
        let kind: String
        let id: String
        let title: String
        var artist: String?
        var album: String?
        var year: Int?
        var seconds: Int?
        var songCount: Int?
        var isExplicit = false
        var source: String?
        var alsoOn: [String] = []
        var namesakes: [String] = []
    }

    private struct Answer: Encodable {
        let query: String
        let firstMs: Int?
        let totalMs: Int
        let failed: Bool
        let late: [String]
        let lead: String
        let top: Row?
        /// What the server put on top, before the tab's own rules.
        let proposed: Row?
        /// The top of the server's last snapshot, which the app may not have taken.
        let raw: Row?
        let songs: [Row]
        let albums: [Row]
        let artists: [Row]
        let playlists: [Row]
        let lyricSongs: [String]
        let counts: [Int]
    }

    static func runIfAsked(
        source: LibrarySourceID, connection: MusicAccountConnection?, capabilities: AllstarrCapabilities?
    ) async {
        guard let path = UserDefaults.standard.string(forKey: "SongbirdDebugSearchAudit"), connection != nil,
            let list = try? String(contentsOfFile: path, encoding: .utf8)
        else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        for query in list.split(separator: "\n").map(String.init) where !query.isEmpty {
            guard !Task.isCancelled else { return }
            let answer = await answer(
                to: query, source: source, connection: connection, capabilities: capabilities)
            if let data = try? encoder.encode(answer), let line = String(bytes: data, encoding: .utf8) {
                print("AUDIT " + line)
                fflush(stdout)
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
        print("AUDIT-END")
        fflush(stdout)
    }

    private static func answer(
        to query: String, source: LibrarySourceID, connection: MusicAccountConnection?,
        capabilities: AllstarrCapabilities?
    ) async -> Answer {
        let model = SearchModel()
        let start = ContinuousClock.now
        func elapsed() -> Int { Int((ContinuousClock.now - start) / .milliseconds(1)) }
        var firstMs: Int?
        let watch = Task {
            while !Task.isCancelled {
                if let results = model.results, !results.merged.isEmpty {
                    firstMs = elapsed()
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        await model.search(
            query: query, source: source, connection: connection, isLyrics: false, capabilities: capabilities)
        let totalMs = elapsed()
        // The lyrics of the library answer beside the names and can change the top of the tab.
        while model.awaitsAllLyrics { try? await Task.sleep(for: .milliseconds(50)) }
        watch.cancel()

        let hits = searchDisplayHits(results: model.results, sections: model.rankedSnapshot?.sections)
        let top = searchTopResult(
            query: query, proposed: model.results?.top, isRanked: model.results?.topIsRanked == true, hits: hits)
        let lead = searchLead(
            query: query, top: top, titleIsKnown: searchTitleIsKnown(query: query, hits: hits),
            lyrics: model.allLyricHits, awaitsLyrics: false)
        let sources = model.results?.sources ?? [:]
        let rows = hits.map { row($0, source: sources[$0.id]) }
        func first(_ kind: String, _ count: Int) -> [Row] { Array(rows.filter { $0.kind == kind }.prefix(count)) }
        let leadName =
            switch lead {
            case .result: "result"
            case .lyric(let hit): "lyric: \(hit.title) - \(hit.artist ?? "")"
            case nil: "none"
            }
        return Answer(
            query: query, firstMs: firstMs, totalMs: totalMs, failed: model.hasError,
            late: model.rankedSnapshot?.late ?? [], lead: leadName,
            top: lead?.result.map { row($0, source: sources[$0.id]) },
            proposed: model.results?.top.map { row($0, source: sources[$0.id]) },
            raw: model.rankedSnapshot?.top.map { row($0, source: sources[$0.id]) }, songs: first("song", 40),
            albums: first("album", 40), artists: first("artist", 12), playlists: first("playlist", 6),
            lyricSongs: model.allLyricHits.prefix(5).map { "\($0.title) - \($0.artist ?? "")" },
            counts: ["song", "album", "artist", "playlist"].map { kind in rows.count { $0.kind == kind } })
    }

    private static func row(_ hit: SearchHit, source: SearchResultSource?) -> Row {
        var row: Row
        switch hit {
        case .song(let song):
            row = Row(kind: "song", id: song.id, title: song.track.title)
            row.artist = song.track.artist
            row.album = song.track.album
            row.isExplicit = song.isExplicit == true
            row.seconds = song.track.duration.map { Int($0) }
        case .album(let album):
            row = Row(kind: "album", id: album.id, title: album.title)
            row.artist = album.artist
            row.year = album.year
            row.songCount = album.songCount
        case .artist(let artist):
            row = Row(kind: "artist", id: artist.id, title: artist.name)
        case .playlist(let playlist):
            row = Row(kind: "playlist", id: playlist.id, title: playlist.name)
        }
        row.source = source?.id
        row.alsoOn = source?.alsoOn.map(\.id) ?? []
        row.namesakes = source?.namesakes.map(\.name) ?? []
        return row
    }
}
#endif
