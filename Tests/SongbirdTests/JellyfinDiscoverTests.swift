import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct JellyfinDiscoverTests {
    @Test(arguments: [7, 8])
    func heavyRotationUsesThirtyDayWindowPlayCountsAndMinimum(count: Int) async throws {
        let songs =
            try (0..<count).map { index in
                try discoverSong(
                    id: "recent-\(index)",
                    playedAt: index == 0 ? "2026-10-03T12:00:00Z" : "2026-10-20T12:00:00Z",
                    playCount: index + 1
                )
            } + [
                discoverSong(id: "outside-window", playedAt: "2026-10-03T11:59:59Z", playCount: 999),
                discoverSong(id: "missing-date", playedAt: nil, playCount: 1_000),
            ]
        let transport = discoverHomeTransport(played: discoverPage(songs))
        let feed = try await library(transport).home(now: discoverDate("2026-11-02T12:00:00Z"))
        if count == 8 {
            let mix = try #require(feed.madeForYou.first)
            #expect(mix.title == "Heavy Rotation")
            #expect(mix.reason == "Your most played, last 30 days")
            #expect(mix.tracks.map(\.id) == (0..<count).reversed().map { "recent-\($0)" })
        } else {
            #expect(feed.madeForYou.isEmpty)
        }
        #expect(await transport.requests.count == 3)
    }

    @Test func heavyRotationCapsSongsAndUsesDistinctAlbumCovers() async throws {
        let songs = try (0..<55).map { index in
            try discoverSong(
                id: "song-\(index)", playedAt: "2026-11-01T12:00:00Z", playCount: index + 1,
                albumId: "album-\(index / 2)"
            )
        }
        let transport = discoverHomeTransport(played: discoverPage(songs))
        let feed = try await library(transport).home(now: discoverDate("2026-11-02T12:00:00Z"))
        let mix = try #require(feed.madeForYou.first)
        #expect(mix.tracks.map(\.id) == (5..<55).reversed().map { "song-\($0)" })
        #expect(mix.duration == 50 * 180)
        #expect(mix.coverURLs.map(\.path) == [27, 26, 25, 24].map { "/jellyfin/Items/album-\($0)/Images/Primary" })
    }

    @Test(arguments: [2026, 2027])
    func longLostUsesLatestMonthAndAddsAnEarlierYear(year: Int) async throws {
        let songs =
            try (0..<8).map { index in
                try discoverSong(
                    id: "lost-\(index)",
                    playedAt: index == 0 ? "2026-05-10T12:00:00Z" : "2026-04-01T12:00:00Z",
                    playCount: index + 3
                )
            } + [
                discoverSong(id: "not-familiar", playedAt: "2025-01-01T12:00:00Z", playCount: 2),
                discoverSong(id: "exactly-120-days", playedAt: "\(year)-07-05T12:00:00Z", playCount: 999),
                discoverSong(id: "no-date", playedAt: nil, playCount: 999),
            ]
        let feed = try await library(discoverHomeTransport(played: discoverPage(songs)))
            .home(now: discoverDate("\(year)-11-02T12:00:00Z"))
        let mix = try #require(feed.madeForYou.first)
        #expect(mix.title == "Long Lost")
        #expect(mix.reason == (year == 2026 ? "Not played since May" : "Not played since May 2026"))
        #expect(mix.tracks.map(\.id) == (0..<8).reversed().map { "lost-\($0)" })
    }

    @Test func longLostRequiresEightSongs() async throws {
        let songs = try (0..<7).map { index in
            try discoverSong(id: "lost-\(index)", playedAt: "2026-05-10T12:00:00Z", playCount: 3)
        }
        let feed = try await library(discoverHomeTransport(played: discoverPage(songs)))
            .home(now: discoverDate("2026-11-02T12:00:00Z"))
        #expect(feed.madeForYou.isEmpty)
    }

    @Test func homeGroupsAlbumsAddsDominantArtistAndBatchesSummaries() async throws {
        let history = try [
            discoverSong(id: "a-old", playedAt: "2026-11-02T07:00:00Z", albumId: "a", artistId: "dominant"),
            discoverSong(id: "b-old", playedAt: "2026-11-02T08:00:00Z", albumId: "b", artistId: "dominant"),
            discoverSong(id: "a-new", playedAt: "2026-11-02T11:00:00Z", albumId: "a", artistId: "dominant"),
            discoverSong(id: "b-new", playedAt: "2026-11-02T09:00:00Z", albumId: "b", artistId: "dominant"),
            discoverSong(id: "a-middle", playedAt: "2026-11-02T10:50:00Z", albumId: "a", artistId: "dominant"),
            discoverSong(id: "c", playedAt: "2026-11-02T11:30:00Z", albumId: "c"),
            discoverSong(id: "d", playedAt: "2026-11-02T09:30:00Z", albumId: "d"),
            discoverSong(id: "e", playedAt: "2026-11-02T10:30:00Z", albumId: "e"),
            discoverSong(id: "f", playedAt: "2026-11-02T10:00:00Z", albumId: "f"),
            discoverSong(id: "g", playedAt: "2026-11-02T08:00:00Z", albumId: "g"),
            discoverSong(id: "undated", playedAt: nil, albumId: "undated"),
        ]
        let recent = try (0..<12).reversed().map { index in
            try discoverSong(id: "recent-\(index)", playedAt: "2026-11-02T11:\(String(format: "%02d", 45 - index)):00Z")
        }
        let summaries = discoverPage([
            #"{"Id":"f","Type":"MusicAlbum","Name":"Album F","AlbumArtist":"Artist"}"#,
            #"{"Id":"e","Type":"MusicAlbum","Name":"Album E","AlbumArtist":"Artist"}"#,
            #"{"Id":"d","Type":"MusicAlbum","Name":"Album D","AlbumArtist":"Artist"}"#,
            #"{"Id":"c","Type":"MusicAlbum","Name":"Album C","AlbumArtist":"Artist"}"#,
            #"{"Id":"a","Type":"MusicAlbum","Name":"Album A","AlbumArtist":"Artist","ProductionYear":2026,"ImageTags":{"Primary":"album-cover"}}"#,
            #"{"Id":"dominant","Type":"MusicArtist","Name":"Juno Reyes","AlbumCount":4,"SongCount":42,"ImageTags":{"Primary":"artist-cover"}}"#,
        ])
        let transport = discoverHomeTransport(
            recent: discoverPage(recent), history: discoverPage(history), summaries: summaries)
        let feed = try await library(transport).home(now: discoverDate("2026-11-02T12:00:00Z"))
        #expect(feed.recentlyPlayed.map(\.id) == (0..<10).map { "recent-\($0)" })
        #expect(feed.recentlyPlayed.first?.playedAt == (try discoverDate("2026-11-02T11:45:00Z")))
        #expect(
            feed.jumpBackIn.map(\.id) == ["album-c", "album-a", "artist-dominant", "album-e", "album-f", "album-d"])
        #expect(feed.jumpBackIn.map(\.playedAt) == feed.jumpBackIn.map(\.playedAt).sorted(by: >))
        let albumTile = try #require(feed.jumpBackIn.first { $0.id == "album-a" })
        let artistTile = try #require(feed.jumpBackIn.first { $0.id == "artist-dominant" })
        guard case .album(let album, let playedAt) = albumTile,
            case .artist(let artist, _) = artistTile
        else {
            Issue.record("Expected album and artist tiles")
            return
        }
        #expect(playedAt == (try discoverDate("2026-11-02T11:00:00Z")))
        #expect(album.title == "Album A" && album.year == 2026)
        #expect(album.artworkURL?.path == "/jellyfin/Items/a/Images/Primary")
        #expect(artist.name == "Juno Reyes" && artist.albumCount == 4 && artist.songCount == 42)
        #expect(artist.artworkURL?.path == "/jellyfin/Items/dominant/Images/Primary")
        let requests = await transport.requests
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { $0.operationID == "GetItems" })
        let parameters = try requests.map { try discoverQuery($0.request) }
        let summaryQuery = try #require(parameters.first { $0["ids"] != nil })
        #expect(summaryQuery["ids"] == "c,a,e,f,d,b,g,dominant")
        for query in parameters {
            #expect(query["userId"] == "user-1")
            #expect(query["recursive"] == "true")
            #expect(query["enableUserData"] == "true")
        }
        for limit in ["10", "50"] {
            let query = try #require(parameters.first { $0["limit"] == limit })
            #expect(query["sortBy"] == "DatePlayed")
            #expect(query["sortOrder"] == "Descending")
            #expect(query["filters"] == "IsPlayed")
            #expect(query["includeItemTypes"] == "Audio")
            #expect(query["fields"]?.contains("MediaSources") != true)
        }
        let mixQuery = try #require(parameters.first { $0["sortBy"] == "PlayCount" })
        #expect(mixQuery["limit"] == "200")
        #expect(mixQuery["filters"] == "IsPlayed")
    }

    @Test(arguments: [4, 5])
    func dominantArtistNeedsFiveSongsAcrossTwoAlbums(count: Int) async throws {
        let songs = try (0..<count).map { index in
            try discoverSong(
                id: "song-\(index)", playedAt: "2026-11-01T12:00:00Z",
                albumId: index == 0 ? "second" : "first", artistId: "artist"
            )
        }
        let transport = discoverHomeTransport(
            history: discoverPage(songs),
            summaries: discoverPage([
                #"{"Id":"first","Type":"MusicAlbum","Name":"First"}"#,
                #"{"Id":"second","Type":"MusicAlbum","Name":"Second"}"#,
            ]))
        let feed = try await library(transport).home(now: discoverDate("2026-11-02T12:00:00Z"))
        #expect(feed.jumpBackIn.contains { $0.id == "artist-artist" } == (count == 5))
    }

    @Test func dominantArtistDoesNotUseOneAlbumOrSongsOutsideTheLastThirty() async throws {
        let oneAlbum = try (0..<5).map { index in
            try discoverSong(
                id: "one-\(index)", playedAt: "2026-11-01T12:00:00Z", albumId: "one", artistId: "one-artist")
        }
        let newer = try (0..<30).map { index in
            try discoverSong(id: "new-\(index)", playedAt: "2026-11-01T12:00:00Z", albumId: "new")
        }
        let older = try (0..<5).map { index in
            try discoverSong(
                id: "old-\(index)", playedAt: "2026-10-01T12:00:00Z",
                albumId: "old-\(index % 2)", artistId: "old-artist"
            )
        }
        for history in [oneAlbum, newer + older] {
            let feed = try await library(discoverHomeTransport(history: discoverPage(history)))
                .home(now: discoverDate("2026-11-02T12:00:00Z"))
            #expect(
                !feed.jumpBackIn.contains {
                    if case .artist = $0 { return true }
                    return false
                })
        }
    }

    @Test func searchRanksNameTierThenKindThenPlayCount() async throws {
        let response = discoverPage([
            #"{"Id":"contains-artist","Type":"MusicArtist","Name":"The Echo Band","UserData":{"PlayCount":999}}"#,
            #"{"Id":"exact-playlist","Type":"Playlist","Name":"ECHO","ChildCount":32,"RunTimeTicks":1800000000,"UserData":{"PlayCount":999}}"#,
            #"{"Id":"prefix-album","Type":"MusicAlbum","Name":"Echo Road","AlbumArtist":"Juno","UserData":{"PlayCount":99}}"#,
            #"{"Id":"exact-song","Type":"Audio","Name":"echo","AlbumArtist":"Juno","UserData":{"PlayCount":999}}"#,
            #"{"Id":"exact-artist-low","Type":"MusicArtist","Name":"ÉCHO","UserData":{"PlayCount":2}}"#,
            #"{"Id":"contains-song","Type":"Audio","Name":"An echo","UserData":{"PlayCount":9999}}"#,
            #"{"Id":"exact-album","Type":"MusicAlbum","Name":"Echo","AlbumArtist":"Juno"}"#,
            #"{"Id":"prefix-artist","Type":"MusicArtist","Name":"Echoes","UserData":{"PlayCount":1}}"#,
            #"{"Id":"exact-artist-high","Type":"MusicArtist","Name":"Echo","UserData":{"PlayCount":10}}"#,
            #"{"Id":"prefix-song","Type":"Audio","Name":"Echo Room","UserData":{"PlayCount":999}}"#,
            #"{"Id":"prefix-playlist","Type":"Playlist","Name":"Echo Radio","UserData":{"PlayCount":9999}}"#,
            #"{"Id":"unrelated","Type":"Audio","Name":"Road","UserData":{"PlayCount":9999}}"#,
        ])
        let transport = JellyfinDiscoverTransport { _, _ in response }
        let results = try await library(transport).search("  eChO\n", limit: 25)
        #expect(
            results.merged.map(\.id) == [
                "artist-exact-artist-high", "artist-exact-artist-low", "album-exact-album", "song-exact-song",
                "playlist-exact-playlist",
                "artist-prefix-artist", "album-prefix-album", "song-prefix-song", "playlist-prefix-playlist",
                "artist-contains-artist", "song-contains-song", "song-unrelated",
            ])
        #expect(results.top == results.merged.first)
        let playlistHit = try #require(results.merged.first { $0.id == "playlist-exact-playlist" })
        guard case .playlist(let playlist) = playlistHit else {
            Issue.record("Expected a playlist search hit")
            return
        }
        #expect(playlist.songCount == 32 && playlist.duration == 180)
        let requests = await transport.requests
        // The search, then the songs and the albums of the artists named exactly so.
        #expect(requests.count == 3)
        let request = try #require(requests.first)
        #expect(request.operationID == "GetItems")
        let query = try discoverQuery(request.request)
        #expect(query["searchTerm"] == "eChO")
        #expect(query["includeItemTypes"] == "Audio,MusicAlbum,MusicArtist,Playlist")
        #expect(query["fields"]?.split(separator: ",").contains("MediaSources") == true)
        #expect(query["userId"] == "user-1")
        #expect(query["recursive"] == "true")
        #expect(query["enableUserData"] == "true")
        #expect(query["limit"] == "25")
    }

    /// A common word fills the one list with songs; the artist and the album of that name are still found.
    @Test func aFullAnswerIsAskedAgainForArtistsAndAlbums() async throws {
        let transport = JellyfinDiscoverTransport { request, _ in
            switch try discoverQuery(request)["includeItemTypes"] {
            case "MusicArtist": return discoverPage([#"{"Id":"artist","Type":"MusicArtist","Name":"Lovejoy"}"#])
            case "MusicAlbum": return discoverPage([#"{"Id":"album","Type":"MusicAlbum","Name":"True Love"}"#])
            default:
                return discoverPage((0..<5).map { #"{"Id":"song-\#($0)","Type":"Audio","Name":"Love \#($0)"}"# })
            }
        }
        let results = try await library(transport).search("love", limit: 5)
        #expect(
            results.merged.map(\.id) == ["artist-artist"] + (0..<5).map { "song-song-\($0)" } + ["album-album"])
        #expect(await transport.requests.count == 3)

        let short = try await library(transport).search("love", limit: 6)
        #expect(short.merged.count == 5)
        #expect(await transport.requests.count == 4)
    }

    /// The server finds an artist by name but none of their music, whose names don't hold it.
    @Test func anArtistTypedInFullBringsTheirMusic() async throws {
        let transport = JellyfinDiscoverTransport { request, _ in
            let query = try discoverQuery(request)
            if query["artistIds"] == "juno" {
                return discoverPage([#"{"Id":"song","Type":"Audio","Name":"Northbound","AlbumArtist":"Juno"}"#])
            }
            if query["albumArtistIds"] == "juno" {
                return discoverPage([#"{"Id":"album","Type":"MusicAlbum","Name":"Open Roads","AlbumArtist":"Juno"}"#])
            }
            return discoverPage([
                #"{"Id":"juno","Type":"MusicArtist","Name":"Juno"}"#,
                #"{"Id":"other","Type":"Audio","Name":"Juno Beach","AlbumArtist":"Someone"}"#,
            ])
        }
        let results = try await library(transport).search("juno")
        #expect(results.merged.map(\.id) == ["artist-juno", "song-other", "album-album", "song-song"])
    }

    @Test func aTitlesMarksDoNotKeepItFromBeingTheOneTyped() async throws {
        let transport = JellyfinDiscoverTransport { _, _ in
            discoverPage([
                #"{"Id":"remix","Type":"MusicAlbum","Name":"HUMBLE. (Remix)","AlbumArtist":"Juno"}"#,
                #"{"Id":"song","Type":"Audio","Name":"HUMBLE.","AlbumArtist":"Juno"}"#,
            ])
        }
        #expect(try await library(transport).search("humble").merged.map(\.id) == ["song-song", "album-remix"])
        let withArtist = try await library(transport).search("humble juno")
        #expect(withArtist.merged.map(\.id) == ["song-song", "album-remix"])
    }

    /// "northbound juno" is in no name. The words before or after it are asked for as a title, and only what credits
    /// the others stays.
    @Test(arguments: ["northbound juno reyes", "juno reyes northbound", "northbound by juno"])
    func aTitleTypedWithItsArtistIsFound(term: String) async throws {
        let transport = JellyfinDiscoverTransport { request, _ in
            guard try discoverQuery(request)["searchTerm"]?.lowercased() == "northbound" else {
                return discoverPage([])
            }
            return discoverPage([
                #"{"Id":"cover","Type":"Audio","Name":"Northbound","AlbumArtist":"Someone","UserData":{"PlayCount":9}}"#,
                #"{"Id":"song","Type":"Audio","Name":"Northbound","Artists":["Juno Reyes"],"AlbumArtist":"Juno Reyes"}"#,
            ])
        }
        let results = try await library(transport).search(term)
        #expect(results.merged.map(\.id) == ["song-song"])
    }

    @Test(arguments: ["", " \n\t "])
    func emptySearchDoesNotRequestItems(term: String) async throws {
        let transport = JellyfinDiscoverTransport { _, _ in
            Issue.record("An empty search must not send a request")
            return discoverPage([])
        }
        let results = try await library(transport).search(term)
        #expect(results.top == nil && results.merged.isEmpty)
        #expect(await transport.requests.isEmpty)
    }

    @Test func songDetailsGroupCreditsAndMapLibraryMetadata() async throws {
        let transport = JellyfinDiscoverTransport { _, _ in
            #"""
            {
              "Id":"song","Type":"Audio","Name":"Northbound","Album":"Open Roads","AlbumId":"album",
              "AlbumArtist":"Juno Reyes","AlbumArtists":[{"Id":"juno","Name":"Juno Reyes"}],
              "Artists":["Juno Reyes","Ada Mirren","ADA MIRREN"],"ProductionYear":2026,
              "AlbumPrimaryImageTag":"album-cover","RunTimeTicks":2052500000,
              "UserData":{"PlayCount":14,"IsFavorite":true,"LastPlayedDate":"2026-11-02T11:46:00Z"},
              "MediaSources":[{"Container":"flac","MediaStreams":[{"Type":"Audio","Codec":"flac","BitDepth":24,"SampleRate":96000}]}],
              "Genres":["Indie Folk"],"Tags":["Acoustic","Road trip"],
              "People":[
                {"Name":"Sam","Type":"Engineer"},
                {"Name":"Ada Mirren","Type":"Producer"},
                {"Name":"Juno Reyes","Type":"Composer"},
                {"Name":"Juno Reyes","Type":"Lyricist"},
                {"Name":"Ada Mirren","Type":"Composer"},
                {"Name":"JUNO REYES","Type":"Composer"},
                {"Name":"Lee","Type":"Unknown","Role":"Lyricist"},
                {"Name":"Robin","Role":"Producer"},
                {"Name":"Pat","Type":"Engineer"},
                {"Name":"Alex","Type":"Conductor"},
                {"Name":"Jo","Role":"Mastering"},
                {"Name":" ","Type":"Composer"},
                {"Name":"Uncredited"}
              ]
            }
            """#
        }
        let detail = try await library(transport).songDetail(id: "song")
        #expect(detail.song.id == "song")
        #expect(detail.song.playCount == 14 && detail.song.isFavorite)
        #expect(detail.song.featuring == ["Ada Mirren"])
        #expect(detail.song.track.duration == 205.25)
        #expect(detail.song.track.artworkURL?.path == "/jellyfin/Items/album/Images/Primary")
        #expect(detail.albumTitle == "Open Roads" && detail.year == 2026)
        #expect(detail.quality.badge == "Hi-Res Lossless")
        #expect(detail.lastPlayed == (try discoverDate("2026-11-02T11:46:00Z")))
        #expect(detail.genres == ["Indie Folk"])
        #expect(detail.tags == ["Acoustic", "Road trip"])
        #expect(
            detail.credits == [
                Credit(role: "Written by", names: ["Juno Reyes", "Ada Mirren"]),
                Credit(role: "Lyrics by", names: ["Juno Reyes", "Lee"]),
                Credit(role: "Produced by", names: ["Ada Mirren", "Robin"]),
                Credit(role: "Engineer", names: ["Sam", "Pat"]),
                Credit(role: "Conductor", names: ["Alex"]),
                Credit(role: "Mastering", names: ["Jo"]),
            ])
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.operationID == "GetItem")
        #expect(request.request.path?.hasPrefix("/Items/song?") == true)
        #expect(try discoverQuery(request.request)["userId"] == "user-1")
    }

    private func library(_ transport: JellyfinDiscoverTransport) -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example/jellyfin")!,
                authorization: "test-authorization", deviceId: "device", userId: "user-1", isAllstarr: false
            ), transport: transport)
    }
}

private func discoverDate(_ value: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: value))
}

private func discoverSong(
    id: String, playedAt: String?, playCount: Int = 1, albumId: String? = nil, artistId: String? = nil
) throws -> String {
    var userData: [String: Any] = ["PlayCount": playCount]
    if let playedAt { userData["LastPlayedDate"] = playedAt }
    var item: [String: Any] = [
        "Id": id, "Type": "Audio", "Name": id, "AlbumArtist": "Juno Reyes",
        "RunTimeTicks": 1_800_000_000, "UserData": userData,
    ]
    if let albumId {
        item["AlbumId"] = albumId
        item["AlbumPrimaryImageTag"] = "cover-\(albumId)"
    }
    if let artistId { item["ArtistItems"] = [["Id": artistId, "Name": "Juno Reyes"]] }
    return String(decoding: try JSONSerialization.data(withJSONObject: item), as: UTF8.self)
}

private func discoverPage(_ items: [String]) -> String {
    "{\"Items\":[\(items.joined(separator: ","))],\"TotalRecordCount\":\(items.count)}"
}

private func discoverQuery(_ request: HTTPRequest) throws -> [String: String] {
    let path = try #require(request.path)
    let url = try #require(URL(string: "https://music.example" + path))
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    // Generated array parameters repeat their name, so retain every value.
    return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { "\($0),\($1)" }
}

private func discoverHomeTransport(
    recent: String = "{\"Items\":[]}", history: String = "{\"Items\":[]}",
    played: String = "{\"Items\":[]}", summaries: String = "{\"Items\":[]}"
) -> JellyfinDiscoverTransport {
    JellyfinDiscoverTransport { request, operationID in
        #expect(operationID == "GetItems")
        let query = try discoverQuery(request)
        if query["ids"] != nil { return summaries }
        if query["sortBy"] == "DatePlayed", query["limit"] == "10" { return recent }
        if query["sortBy"] == "DatePlayed", query["limit"] == "50" { return history }
        return played
    }
}

private actor JellyfinDiscoverTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let operationID: String
    }

    private(set) var requests: [RecordedRequest] = []
    private let reply: @Sendable (HTTPRequest, String) throws -> String

    init(reply: @escaping @Sendable (HTTPRequest, String) throws -> String) {
        self.reply = reply
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(RecordedRequest(request: request, operationID: operationID))
        let json = try reply(request, operationID)
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
