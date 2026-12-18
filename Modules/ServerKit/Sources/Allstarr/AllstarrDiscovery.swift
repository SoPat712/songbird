import Foundation
import SongbirdModels

/// The release inbox and follows, where a song appears, and albums like another, in place of the retired API's
/// `releases`, `artists/{id}/follow`, `items/{id}/appearances` and `items/{id}/similar`.
///
/// allstarr names things by its own ids (`alb_…`, `art_…`, `pl_…`), which the app's pages can't open. Each answer also
/// carries the id a page opens by: the media server's for something in the library (`libraryId`,
/// `albumLibraryId`, `playlistLibraryId`), or the older `ext-` id of something on a service (`aliases`).
enum AllstarrDiscovery {
    static func releasesRequest(connection: JellyfinConnection) throws -> URLRequest {
        request(try connection.url(path: ["allstarr", "v1", "releases"], query: []), connection: connection)
    }

    static func followRequest(_ follows: Bool, artistId: String, connection: JellyfinConnection) throws -> URLRequest {
        var request = request(
            try connection.url(path: ["allstarr", "v1", "artists", artistId, "follow"], query: []),
            connection: connection
        )
        request.httpMethod = follows ? "PUT" : "DELETE"
        return request
    }

    static func appearancesRequest(itemId: String, connection: JellyfinConnection) throws -> URLRequest {
        request(
            try connection.url(path: ["allstarr", "v1", "tracks", itemId, "appearances"], query: []),
            connection: connection
        )
    }

    /// A whole album's appearances: the song route's answer, with `albumId` in place of `trackId`.
    static func albumAppearancesRequest(albumId: String, connection: JellyfinConnection) throws -> URLRequest {
        request(
            try connection.url(path: ["allstarr", "v1", "albums", albumId, "appearances"], query: []),
            connection: connection
        )
    }

    static func similarAlbumsRequest(albumId: String, limit: Int, connection: JellyfinConnection) throws -> URLRequest {
        request(
            try connection.url(
                path: ["allstarr", "v1", "albums", albumId, "similar"],
                query: [URLQueryItem(name: "limit", value: String(limit))]
            ), connection: connection)
    }

    /// The inbox in the server's order. A release this build can't read is left out instead of failing the list.
    static func releases(
        from data: Data, connection: JellyfinConnection
    ) throws -> (releases: [AllstarrRelease], followedArtists: [AllstarrReleaseArtist]) {
        let answer = try JSONDecoder().decode(ReleasesAnswer.self, from: data)
        let releases = answer.releases.compactMap(\.value).map { row in
            AllstarrRelease(
                id: row.id, title: row.title, kind: row.kind, date: row.releaseDate,
                artist: row.artist.artist(connection),
                albumId: row.albumLibraryId ?? row.albumAliases?.first ?? row.albumId,
                coverURL: resource(row.coverUrl, connection)
            )
        }
        return (releases, answer.followedArtists.compactMap(\.value).map { $0.artist(connection) })
    }

    /// The artist a follow or unfollow answered with.
    static func followedArtist(from data: Data, connection: JellyfinConnection) throws -> AllstarrReleaseArtist {
        try JSONDecoder().decode(FollowAnswer.self, from: data).artist.artist(connection)
    }

    /// The listener's mixes and synced playlists holding a song. A playlist is named by the media server's id, which
    /// its page opens by; one without it can't be opened and is left out, as is a kind this build has no tile for.
    static func appearances(from data: Data, connection: JellyfinConnection) throws -> [AllstarrAppearance] {
        try JSONDecoder().decode(AppearancesAnswer.self, from: data).appearances.compactMap(\.value).compactMap { row in
            guard let kind = AllstarrAppearance.Kind(rawValue: row.kind) else { return nil }
            if kind == .playlist, row.playlistLibraryId == nil { return nil }
            return AllstarrAppearance(
                kind: kind, id: kind == .playlist ? row.playlistLibraryId ?? row.id : row.id,
                title: row.title, subtitle: row.subtitle, coverURL: resource(row.coverUrl, connection),
                songCount: row.matchedSongCount, playlistId: row.playlistLibraryId
            )
        }
    }

    static func similarAlbums(from data: Data, connection: JellyfinConnection) throws -> [AllstarrSimilarAlbum] {
        try JSONDecoder().decode(SimilarAnswer.self, from: data).albums.compactMap(\.value).map { row in
            let id = row.libraryId ?? row.aliases?.first ?? row.id
            return AllstarrSimilarAlbum(
                album: AlbumSummary(
                    id: id, title: row.title, artist: row.artists.map(\.name).joined(separator: ", "), year: row.year,
                    artworkURL: resource(row.artwork?.url, connection)
                        // A library album without a named cover has the media server's own.
                        ?? row.libraryId.flatMap {
                            try? connection.url(
                                path: ["Items", $0, "Images", "Primary"],
                                query: [
                                    URLQueryItem(name: "fillWidth", value: "600"),
                                    URLQueryItem(name: "quality", value: "90"),
                                ])
                        },
                    songCount: row.songCount
                ),
                artistId: row.artists.first?.pageID, source: row.source, isExternal: row.isExternal,
                provider: row.provider.map {
                    AllstarrProvider(
                        id: $0.id, name: $0.name, iconURL: resource($0.iconUrl, connection),
                        glyphURL: resource($0.glyphUrl, connection)
                    )
                }
            )
        }
    }

    private static func request(_ url: URL, connection: JellyfinConnection) -> URLRequest {
        var request = URLRequest(url: url)
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func resource(_ path: String?, _ connection: JellyfinConnection) -> URL? {
        let url = connection.allstarrResourceURL(path)
        if let url { CoverVersions.shared.note(url) }
        return url
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: any Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    private struct ReleasesAnswer: Decodable {
        let releases: [Lossy<Release>]
        let followedArtists: [Lossy<Artist>]
    }

    private struct FollowAnswer: Decodable {
        let artist: Artist
    }

    private struct Release: Decodable {
        let id: String
        let title: String
        let kind: String
        let releaseDate: String?
        let artist: Artist
        let albumId: String
        let albumLibraryId: String?
        let albumAliases: [String]?
        let coverUrl: String?
    }

    private struct Artist: Decodable {
        let id: String?
        let name: String
        let imageUrl: String?
        let libraryId: String?
        let aliases: [String]?

        func artist(_ connection: JellyfinConnection) -> AllstarrReleaseArtist {
            AllstarrReleaseArtist(
                artistId: libraryId ?? aliases?.first ?? id, name: name,
                imageURL: connection.allstarrArtistImageURL(imageUrl)
            )
        }
    }

    private struct AppearancesAnswer: Decodable {
        let appearances: [Lossy<Appearance>]
    }

    private struct Appearance: Decodable {
        let kind: String
        let id: String
        let title: String
        let subtitle: String?
        let coverUrl: String?
        let matchedSongCount: Int
        let playlistLibraryId: String?
    }

    private struct SimilarAnswer: Decodable {
        let albums: [Lossy<Album>]
    }

    private struct Album: Decodable {
        let id: String
        let title: String
        let artists: [BatchTrack.Ref]
        let year: Int?
        let isExternal: Bool
        let artwork: BatchTrack.Artwork?
        let songCount: Int?
        let source: String
        let provider: BatchTrack.Provider?
        let libraryId: String?
        let aliases: [String]?
    }
}
