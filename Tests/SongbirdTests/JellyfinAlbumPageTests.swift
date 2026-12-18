import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@Suite(.serialized)
struct JellyfinAlbumPageTests {
    private func connection(userId: String = UUID().uuidString) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
            deviceId: "device", userId: userId, isAllstarr: false
        )
    }

    @Test func playlistsFeaturingAnAlbumListMostSongsFirstAndSkipTheRest() async throws {
        let transport = AlbumPageTestTransport()
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let appearances = try await library.playlists(featuringAlbum: "talk")
        #expect(appearances.map(\.playlist.name) == ["Late night", "Road trip"])
        #expect(appearances.map(\.songCount) == [2, 1])
    }

    @Test func aPlaylistIsReadAgainOnlyWhenItsSongCountChanges() async throws {
        let transport = AlbumPageTestTransport()
        let instant = Mutex(ContinuousClock.now)
        let reads = JellyfinReadCache(now: { instant.withLock { $0 } })
        let library = JellyfinLibrary(connection: connection(), transport: transport, reads: reads)
        _ = try await library.playlists(featuringAlbum: "talk")
        #expect(await transport.playlistReads == 3)
        _ = try await library.playlists(featuringAlbum: "other")
        #expect(await transport.playlistReads == 3)
        await transport.addSong(toPlaylist: "road")
        instant.withLock { $0 = $0.advanced(by: .seconds(4)) }
        let appearances = try await library.playlists(featuringAlbum: "talk")
        #expect(await transport.playlistReads == 4)
        #expect(appearances.first { $0.playlist.id == "road" }?.songCount == 2)
    }

    @Test func similarAlbumsKeepOnlyAlbumsWithTheirSongCounts() async throws {
        let library = JellyfinLibrary(connection: connection(), transport: AlbumPageTestTransport())
        let albums = try await library.similarAlbums(to: "talk")
        #expect(albums.map(\.id) == ["free-spirit"])
        #expect(albums.first?.songCount == 17)
    }

    /// With allstarr, Similar Items carry each album's source and service mark.
    @Test func similarItemsFromAllstarrBecomeBadgedPicks() async throws {
        let library = JellyfinLibrary(
            connection: connection(), transport: AlbumPageTestTransport(sendsAllstarrPicks: true))
        let picks = try await library.similarAlbumPicks(to: "talk")
        #expect(picks.map(\.id) == ["free-spirit", "ext-deezer-album-7"])
        #expect(picks.map(\.source) == ["library", "deezer"])
        #expect(picks.map(\.isExternal) == [false, true])
        #expect(picks.map { $0.provider?.name } == ["Jellyfin", "Deezer"])
        // Icon paths stay under the listener's mount, here /jellyfin.
        #expect(
            picks.last?.provider?.iconURL?.absoluteString
                == "https://music.example/jellyfin/allstarr/v1/providers/deezer/icon")
        #expect(
            picks.last?.provider?.glyphURL?.absoluteString
                == "https://music.example/jellyfin/allstarr/v1/providers/deezer/icon?variant=glyph")
        #expect(picks.last?.artistId == "ext-deezer-artist-9")
        #expect(picks.first?.album.songCount == 17)
    }

    @Test func similarItemsWithoutAllstarrFieldsArePlainLibraryPicks() async throws {
        let library = JellyfinLibrary(connection: connection(), transport: AlbumPageTestTransport())
        let picks = try await library.similarAlbumPicks(to: "talk")
        #expect(picks.map(\.id) == ["free-spirit"])
        #expect(picks.first?.source == "library")
        #expect(picks.first?.provider == nil)
    }
}

private actor AlbumPageTestTransport: ClientTransport {
    private(set) var playlistReads = 0
    /// Answers Similar Items like allstarr: a library album and a service album, each with its source and mark.
    let sendsAllstarrPicks: Bool

    init(sendsAllstarrPicks: Bool = false) {
        self.sendsAllstarrPicks = sendsAllstarrPicks
    }
    private var playlists: [String: [String]] = [
        "road": ["talk", "other"],
        "late": ["talk", "talk", "other"],
        "gym": ["other"],
    ]

    func addSong(toPlaylist id: String) {
        playlists[id, default: []].append("talk")
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let json: String
        switch operationID {
        case "GetPlaylistItems":
            playlistReads += 1
            let id = playlists.keys.first { request.path?.contains("/Playlists/\($0)/") == true } ?? ""
            let items = (playlists[id] ?? []).enumerated().map { index, album in
                #"{"Id":"\#(id)-\#(index)","Name":"Song","Type":"Audio","AlbumId":"\#(album)"}"#
            }
            json = #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#
        case "GetSimilarItems" where sendsAllstarrPicks:
            json = #"""
                {"AllstarrBasedOn":"Talk","Items":[
                {"Id":"free-spirit","Name":"Free Spirit","Type":"MusicAlbum","ChildCount":17,"AllstarrSource":"library",
                 "AllstarrProvider":{"id":"jellyfin","name":"Jellyfin","iconUrl":"/allstarr/v1/providers/jellyfin/icon","glyphUrl":"/allstarr/v1/providers/jellyfin/icon?variant=glyph"}},
                {"Id":"ext-deezer-album-7","Name":"Service Album","Type":"MusicAlbum","ChildCount":12,"AllstarrSource":"deezer",
                 "AlbumArtists":[{"Name":"Someone","Id":"ext-deezer-artist-9"}],
                 "AllstarrProvider":{"id":"deezer","name":"Deezer","iconUrl":"/allstarr/v1/providers/deezer/icon","glyphUrl":"/allstarr/v1/providers/deezer/icon?variant=glyph"}},
                {"Id":"talk","Name":"Talk","Type":"MusicAlbum"}]}
                """#
        case "GetSimilarItems":
            json =
                #"{"Items":[{"Id":"free-spirit","Name":"Free Spirit","Type":"MusicAlbum","ChildCount":17},{"Id":"song","Name":"Song","Type":"Audio"},{"Id":"talk","Name":"Talk","Type":"MusicAlbum"}]}"#
        default:
            let entries = [("road", "Road trip"), ("late", "Late night"), ("gym", "Gym")].map { id, name in
                #"{"Id":"\#(id)","Name":"\#(name)","Type":"Playlist","ChildCount":\#(playlists[id]?.count ?? 0)}"#
            }
            json = #"{"Items":[\#(entries.joined(separator: ","))],"TotalRecordCount":3}"#
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
