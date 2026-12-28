import Foundation
import SongbirdModels

/// allstarr's search stream (`GET /allstarr/v1/search`): the same replacing snapshots as the retired API's ranked
/// stream, in the current one's shapes. A song is a whole track; an album, an artist and a playlist are summaries; and
/// each, like every linked copy, names the id its page opens by: `libraryId` when it is in the listener's library, else
/// its older `ext-` id in `aliases` (Allstarr e77710ed).
enum AllstarrSearch {
    /// `sources` names the services to ask by their provider IDs, all of them when it is empty; only for a server with
    /// `searchSources`.
    static func request(
        term: String, limit: Int, sources: [String] = [], connection: JellyfinConnection
    ) throws -> URLRequest {
        var request = URLRequest(
            url: try connection.url(
                path: ["allstarr", "v1", "search"],
                query: [
                    URLQueryItem(name: "q", value: term), URLQueryItem(name: "limit", value: String(limit)),
                    URLQueryItem(name: "types", value: "songs,albums,artists,playlists"),
                ] + (sources.isEmpty ? [] : [URLQueryItem(name: "sources", value: sources.joined(separator: ","))])),
            cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        return request
    }

    /// One line of the stream as the snapshot the search screen takes. A hit this build can't read is left out;
    /// every list keeps the server's order.
    static func snapshot(
        from line: Data, connection: JellyfinConnection, library: SearchResultSource?
    ) throws -> RankedSearchSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        let line = try decoder.decode(Line.self, from: line)
        // A service can be counted here without a hit in the lists that would name it.
        for (id, name) in line.sourceNames?.value ?? [:] { ServiceNames.shared.remember(name, for: id) }
        var sources: [String: SearchResultSource] = [:]
        func hit(_ entry: Lossy<Hit>) -> SearchHit? {
            guard let entry = entry.value, let found = entry.hit(connection: connection) else { return nil }
            entry.nameServices(of: found)
            let own = entry.source.flatMap { id in id.isEmpty ? nil : SearchResultSource(id: id, name: entry.sourceName)
            }
            // A hit can come twice (the top match and its place in a list); the first copy's source stands, and a
            // later one only fills what it lacked.
            if let source = SearchResultSource.resolved(
                own, for: found, library: library, alsoOn: entry.linked, namesakes: entry.namesakes
            ) {
                if var known = sources[found.id] {
                    if known.name == nil { known.name = source.name }
                    if known.alsoOn.isEmpty { known.alsoOn = source.alsoOn }
                    if known.namesakes.isEmpty { known.namesakes = source.namesakes }
                    sources[found.id] = known
                } else {
                    sources[found.id] = source
                }
            }
            return found
        }
        let top = line.top.flatMap(hit)
        let items = (line.items ?? []).compactMap(hit)
        let sections = RankedSearchSections(
            songs: (line.sections?.songs ?? []).compactMap(hit), albums: (line.sections?.albums ?? []).compactMap(hit),
            artists: (line.sections?.artists ?? []).compactMap(hit),
            playlists: (line.sections?.playlists ?? []).compactMap(hit)
        )
        return RankedSearchSnapshot(
            revision: line.revision, done: line.done ?? false, providers: line.providers ?? [], late: line.late ?? [],
            top: top, items: items, sections: sections, sources: sources, matches: line.matches?.value ?? [:]
        )
    }

    /// The id a page opens by: the media server's, else the older service id, else allstarr's own.
    private static func pageID(libraryId: String?, aliases: [String]?, id: String) -> String {
        libraryId ?? aliases?.first { $0.hasPrefix("ext-") } ?? aliases?.first ?? id
    }

    /// A whole track as a list's row, by the id its pages and playback use.
    static func song(_ track: BatchTrack, connection: JellyfinConnection) -> LibraryTrack {
        let id =
            track.libraryItemId ?? track.aliases.first { $0.hasPrefix("ext-") } ?? track.aliases.first ?? track.id
        return LibraryTrack(
            track: PlayableTrack(
                id: id, title: track.title, artist: track.artists.map(\.name).joined(separator: ", "),
                artistId: track.artists.first?.pageID, artists: track.artists.credits, album: track.album?.name,
                albumId: track.album?.pageID,
                discNumber: track.disc, trackNumber: track.track,
                duration: track.durationMs.map { Double($0) / 1_000 },
                artworkURL: cover(
                    track.artwork?.url, libraryId: track.album?.libraryId ?? track.libraryItemId,
                    connection: connection
                ),
                trackGain: track.trackGainDb, albumGain: track.albumGainDb,
                container: track.format?.container, bitrate: track.format?.bitrate
            ),
            playCount: track.playCount ?? 0, isFavorite: track.saved, isExplicit: track.explicit
        )
    }

    private static func cover(_ path: String?, libraryId: String?, connection: JellyfinConnection) -> URL? {
        if let url = connection.allstarrResourceURL(path) {
            CoverVersions.shared.note(url)
            return url
        }
        // A library item whose summary names no cover has its own, as the retired API's items did.
        return libraryId.flatMap {
            try? connection.url(
                path: ["Items", $0, "Images", "Primary"],
                query: [
                    URLQueryItem(name: "fillWidth", value: "600"), URLQueryItem(name: "quality", value: "90"),
                ])
        }
    }

    private struct Line: Decodable {
        let revision: Int
        let done: Bool?
        let providers: [String]?
        let late: [String]?
        let top: Lossy<Hit>?
        let items: [Lossy<Hit>]?
        let sections: Sections?
        let matches: Lossy<[String: RankedSearchMatches]>?
        let sourceNames: Lossy<[String: String]>?
    }

    private struct Sections: Decodable {
        let songs: [Lossy<Hit>]?
        let albums: [Lossy<Hit>]?
        let artists: [Lossy<Hit>]?
        let playlists: [Lossy<Hit>]?
    }

    private struct Hit: Decodable {
        let source: String?
        let sourceName: String?
        let track: BatchTrack?
        let album: Album?
        let artist: Artist?
        let playlist: Playlist?
        /// A song or album that stands for several proven copies lists each, its own first.
        let alsoOn: [Linked]?

        func hit(connection: JellyfinConnection) -> SearchHit? {
            if let track {
                return .song(AllstarrSearch.song(track, connection: connection))
            }
            if let album {
                return .album(
                    AlbumSummary(
                        id: AllstarrSearch.pageID(libraryId: album.libraryId, aliases: album.aliases, id: album.id),
                        title: album.title, artist: album.artists?.first?.name ?? "", year: album.year,
                        artworkURL: AllstarrSearch.cover(
                            album.artwork?.url, libraryId: album.libraryId, connection: connection),
                        songCount: album.songCount
                    ))
            }
            if let artist {
                return .artist(
                    ArtistSummary(
                        id: AllstarrSearch.pageID(libraryId: artist.libraryId, aliases: artist.aliases, id: artist.id),
                        name: artist.name, artworkURL: connection.allstarrArtistImageURL(artist.artwork?.url)
                    ))
            }
            if let playlist {
                return .playlist(
                    PlaylistSummary(
                        id: AllstarrSearch.pageID(
                            libraryId: playlist.libraryId, aliases: playlist.aliases, id: playlist.id),
                        name: playlist.name, songCount: playlist.trackCount ?? 0, duration: 0,
                        artworkURL: AllstarrSearch.cover(
                            playlist.artwork?.url, libraryId: playlist.libraryId, connection: connection),
                        dateCreated: nil
                    ))
            }
            return nil
        }

        /// An album or artist found in one place is there under that service's own id; found in several, each copy is.
        func nameServices(of found: SearchHit) {
            let copies = linked
            for copy in copies { copy.itemID.map { ServiceNames.shared.remember(copy.name, forItem: $0) } }
            guard copies.isEmpty else { return }
            switch found {
            case .album(let album): ServiceNames.shared.remember(sourceName, forItem: album.id)
            case .artist(let artist): ServiceNames.shared.remember(sourceName, forItem: artist.id)
            default: break
            }
        }

        /// The other places this hit is, each service once, in the server's order.
        var linked: [SearchResultSource] {
            var seen: Set<String> = []
            return (artist?.alsoOn ?? alsoOn ?? []).compactMap { entry in
                guard let id = entry.source, !id.isEmpty, seen.insert(id).inserted else { return nil }
                return SearchResultSource(
                    id: id, name: entry.sourceName?.isEmpty == false ? entry.sourceName : nil,
                    itemID: entry.id.map {
                        AllstarrSearch.pageID(libraryId: entry.libraryId, aliases: entry.aliases, id: $0)
                    }
                )
            }
        }

        /// Library artists of the same name that a service artist isn't tied to.
        var namesakes: [SearchNamesake] {
            (artist?.namesakes ?? []).compactMap { entry in
                guard let id = entry.libraryId ?? entry.id, !id.isEmpty else { return nil }
                return SearchNamesake(id: id, name: entry.name)
            }
        }
    }

    private struct Album: Decodable {
        let id: String
        let title: String
        let artists: [BatchTrack.Ref]?
        let year: Int?
        let artwork: BatchTrack.Artwork?
        let songCount: Int?
        let libraryId: String?
        let aliases: [String]?
    }

    private struct Artist: Decodable {
        let id: String
        let name: String
        let artwork: BatchTrack.Artwork?
        let alsoOn: [Linked]?
        let namesakes: [BatchTrack.Ref]?
        let libraryId: String?
        let aliases: [String]?
    }

    private struct Playlist: Decodable {
        let id: String
        let name: String
        let trackCount: Int?
        let artwork: BatchTrack.Artwork?
        let libraryId: String?
        let aliases: [String]?
    }

    private struct Linked: Decodable {
        let source: String?
        let sourceName: String?
        let id: String?
        let libraryId: String?
        let aliases: [String]?
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }
}
