import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct JellyfinCollectionsTests {
    private func connection() -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device-1",
            userId: "user-1",
            isAllstarr: false
        )
    }

    @Test func artistAvatarLoadsOnlyTheHeaderForALargeCatalog() async throws {
        let transport = JellyfinCollectionsTransport { _, operationID in
            #expect(operationID == "GetItem")
            return .json(
                #"{"Id":"artist-1","Name":"Juno Reyes","AlbumCount":100,"SongCount":2000,"ImageTags":{"Primary":"portrait"}}"#
            )
        }

        let artist = try await JellyfinLibrary(connection: connection(), transport: transport).artistSummary(
            id: "artist-1")

        #expect(artist.name == "Juno Reyes")
        #expect(artist.albumCount == 100)
        #expect(artist.songCount == 2_000)
        let artwork = try #require(artist.artworkURL)
        #expect(artwork.path(percentEncoded: false) == "/jellyfin/Items/artist-1/Images/Primary")
        #expect(collectionQuery(artwork)["tag"] == ["portrait"])
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(try collectionPath(request.request) == "/Items/artist-1")
        #expect(try collectionQuery(request.request)["userId"] == ["user-1"])
        #expect(request.request.headerFields[.authorization] == connection().authorization)
    }

    @Test func largeLibraryStartsWithOnePageAndKeepsTheTotalForContinuation() async throws {
        let transport = JellyfinCollectionsTransport { _, _ in
            .json(
                #"{"Items":[{"Id":"first","Name":"First"},{"Id":"second","Name":"Second"}],"TotalRecordCount":60000}"#)
        }

        let page = try await JellyfinLibrary(connection: connection(), transport: transport)
            .songs(startIndex: 0, limit: 200)

        #expect(page.songs.map(\.id) == ["first", "second"])
        #expect(page.total == 60_000)
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(try collectionQuery(request.request)["startIndex"] == ["0"])
        #expect(try collectionQuery(request.request)["limit"] == ["200"])
    }

    @Test func largePlaylistPlaybackAndArtworkLoadOnlyTheFirstEntryPage() async throws {
        let transport = JellyfinCollectionsTransport { _, operationID in
            .json(
                operationID == "GetItem"
                    ? #"{"Id":"playlist-1","Name":"Roads","ChildCount":0}"#
                    : #"{"Items":[{"Id":"song","PlaylistItemId":"entry-a","ImageTags":{"Primary":"cover-a"}},{"Id":"song","PlaylistItemId":"entry-b","ImageTags":{"Primary":"cover-b"}}],"TotalRecordCount":5000}"#
            )
        }

        let detail = try await JellyfinLibrary(connection: connection(), transport: transport)
            .playlist(id: "playlist-1", entryLimit: 200)

        #expect(detail.summary.songCount == 5_000)
        #expect(detail.entries.map(\.id) == ["entry-a", "entry-b"])
        #expect(detail.entries.map(\.song.id) == ["song", "song"])
        #expect(detail.entries.compactMap(\.song.track.artworkURL).count == 2)
        let requests = await transport.requests
        #expect(requests.filter { $0.operationID == "GetPlaylistItems" }.count == 1)
        let entries = try #require(requests.first { $0.operationID == "GetPlaylistItems" })
        #expect(try collectionQuery(entries.request)["startIndex"] == ["0"])
        #expect(try collectionQuery(entries.request)["limit"] == ["200"])
    }

    @Test(arguments: ArtistSort.allCases)
    func artistsSendSortAndMapOptionalCounts(sort: ArtistSort) async throws {
        let transport = JellyfinCollectionsTransport { _, _ in
            .json(
                #"{"Items":[{"Id":"artist-1","Name":"Juno Reyes","AlbumCount":3,"ChildCount":8,"SongCount":27,"ImageTags":{"Primary":"artist-cover"}},{"Id":"artist-2","Name":"Ada Mirren","ChildCount":4},{"Id":"artist-3","Name":"No Counts"}],"TotalRecordCount":93}"#
            )
        }
        let result = try await JellyfinLibrary(connection: connection(), transport: transport).artists(
            sort: sort, startIndex: 10, limit: 25)
        #expect(result.total == 93)
        #expect(result.artists.map(\.name) == ["Juno Reyes", "Ada Mirren", "No Counts"])
        let artist = try #require(result.artists.first)
        #expect(artist.albumCount == 3)
        #expect(artist.songCount == 27)
        #expect(artist.artworkURL?.path == "/jellyfin/Items/artist-1/Images/Primary")
        let artwork = try #require(artist.artworkURL)
        #expect(collectionQuery(artwork)["tag"] == ["artist-cover"])
        #expect(collectionQuery(artwork)["fillWidth"] == ["600"])
        #expect(result.artists[1].albumCount == 4)
        #expect(result.artists[1].songCount == nil)
        #expect(result.artists[1].artworkURL == nil)
        #expect(result.artists[2].albumCount == nil)
        #expect(result.artists[2].songCount == nil)
        let requests = await transport.requests
        let request = try #require(requests.first)
        #expect(request.operationID == "GetAlbumArtists")
        #expect(try collectionPath(request.request) == "/Artists/AlbumArtists")
        let query = try collectionQuery(request.request)
        #expect(query["userId"] == ["user-1"])
        #expect(query["startIndex"] == ["10"])
        #expect(query["limit"] == ["25"])
        #expect(query["fields"] == ["ChildCount", "ItemCounts"])
        #expect(query["enableTotalRecordCount"] == ["true"])
        #expect(query["sortBy"] == [sort == .name ? "SortName" : "DateCreated"])
        #expect(query["sortOrder"] == [sort == .name ? "Ascending" : "Descending"])
        #expect(request.request.headerFields[.authorization] == connection().authorization)
    }

    @Test(arguments: [false, true])
    func artistDetailsRankSongsAndPreferArtistGenres(hasArtistGenres: Bool) async throws {
        let transport = JellyfinCollectionsTransport { request, operationID in
            if operationID == "GetItem" {
                let genres = hasArtistGenres ? #", "Genres":["Indie Folk"]"# : ""
                return .json(
                    #"{"Id":"artist-1","Name":"Juno Reyes","AlbumCount":3,"SongCount":12,"UserData":{"IsFavorite":true}"#
                        + genres + "}")
            }
            let query = try collectionQuery(request)
            if query["includeItemTypes"] == ["MusicAlbum"] {
                return .json(collectionArtistAlbumsFixture)
            }
            return .json(collectionArtistSongsFixture)
        }
        let detail = try await JellyfinLibrary(connection: connection(), transport: transport).artist(id: "artist-1")
        #expect(detail.summary.id == "artist-1")
        #expect(detail.summary.albumCount == 3)
        #expect(detail.summary.songCount == 12)
        #expect(detail.isFavorite)
        #expect(detail.playCount == 40)
        #expect(detail.genres == (hasArtistGenres ? ["Indie Folk"] : ["Folk", "Ambient", "Rock"]))
        #expect(detail.albums.map(\.id) == ["new", "old", "older"])
        #expect(detail.latestRelease?.id == "new")
        #expect(detail.latestRelease?.year == 2026)
        #expect(detail.latestRelease?.artworkURL?.path == "/jellyfin/Items/new/Images/Primary")
        #expect(
            detail.topSongs.map(\.id) == [
                "most", "rated", "new-first", "new-second", "new-disc", "old-tie",
                "unplayed-rated", "unplayed-new1", "unplayed-new2", "unplayed-old",
            ])
        #expect(detail.topSongs.first?.playCount == 20)
        #expect(detail.topSongs.first?.isFavorite == true)
        #expect(detail.topSongs.first?.track.artistId == "artist-1")
        let requests = await transport.requests
        #expect(requests.count == 3)
        for request in requests {
            #expect(request.request.method == .get)
            #expect(try collectionQuery(request.request)["userId"] == ["user-1"])
        }
        let item = try #require(requests.first { $0.operationID == "GetItem" })
        #expect(try collectionPath(item.request) == "/Items/artist-1")
        let albums = try #require(
            requests.first { (try? collectionQuery($0.request)["albumArtistIds"]) == ["artist-1"] })
        #expect(try collectionPath(albums.request) == "/Items")
        let albumQuery = try collectionQuery(albums.request)
        #expect(albumQuery["includeItemTypes"] == ["MusicAlbum"])
        #expect(albumQuery["recursive"] == ["true"])
        #expect(albumQuery["fields"]?.contains("Genres") == true)
        #expect(albumQuery["sortBy"] == ["PremiereDate", "ProductionYear"])
        #expect(albumQuery["sortOrder"] == ["Descending"])
        let songs = try #require(requests.first { (try? collectionQuery($0.request)["artistIds"]) == ["artist-1"] })
        #expect(try collectionPath(songs.request) == "/Items")
        let songQuery = try collectionQuery(songs.request)
        #expect(songQuery["includeItemTypes"] == ["Audio"])
        #expect(songQuery["recursive"] == ["true"])
        #expect(songQuery["fields"] == ["MediaSources"])
        #expect(songQuery["enableUserData"] == ["true"])
    }

    @Test func artistDetailsAggregateEveryPage() async throws {
        let transport = JellyfinCollectionsTransport { request, operationID in
            if operationID == "GetItem" { return .json(#"{"Id":"artist-1"}"#) }
            let query = try collectionQuery(request)
            let secondPage = query["startIndex"] == ["1"]
            if query["includeItemTypes"] == ["MusicAlbum"] {
                return .json(
                    secondPage
                        ? #"{"Items":[{"Id":"old","Genres":["Folk"]}],"TotalRecordCount":2}"#
                        : #"{"Items":[{"Id":"new","Genres":["Folk"]}],"TotalRecordCount":2}"#)
            }
            return .json(
                secondPage
                    ? #"{"Items":[{"Id":"second","UserData":{"PlayCount":8}}],"TotalRecordCount":2}"#
                    : #"{"Items":[{"Id":"first","UserData":{"PlayCount":2}}],"TotalRecordCount":2}"#)
        }
        let detail = try await JellyfinLibrary(connection: connection(), transport: transport).artist(id: "artist-1")
        #expect(detail.playCount == 10)
        #expect(detail.topSongs.map(\.id) == ["second", "first"])
        #expect(detail.albums.map(\.id) == ["new", "old"])
        #expect(detail.genres == ["Folk"])
        let requests = await transport.requests
        #expect(requests.count == 5)
        #expect(requests.filter { (try? collectionQuery($0.request)["startIndex"]) == ["1"] }.count == 2)
    }

    @Test func playlistsMapMetadataAndLoadEveryPage() async throws {
        let transport = JellyfinCollectionsTransport { request, _ in
            if try collectionQuery(request)["startIndex"] == ["0"] {
                return .json("{\"Items\":[\(collectionPlaylistFixture)],\"TotalRecordCount\":2}")
            }
            return .json(
                #"{"Items":[{"Id":"playlist-2","Name":"Empty"},{"Id":"playlist-3","Name":"Cumulative","ChildCount":3,"CumulativeRunTimeTicks":6000000000}],"TotalRecordCount":3}"#
            )
        }
        let playlists = try await JellyfinLibrary(connection: connection(), transport: transport).playlists()
        #expect(playlists.map(\.id) == ["playlist-1", "playlist-2", "playlist-3"])
        // Servers report a playlist's length only as cumulative run time.
        #expect(playlists[2].duration == 600)
        let playlist = try #require(playlists.first)
        #expect(playlist.name == "Open Roads")
        #expect(playlist.songCount == 2)
        #expect(playlist.duration == 215.25)
        #expect(playlist.dateCreated != nil)
        #expect(playlist.artworkURL?.path == "/jellyfin/Items/playlist-1/Images/Primary")
        #expect(playlist.artworkURL.flatMap { collectionQuery($0)["tag"] } == ["playlist-cover"])
        #expect(playlists[1].songCount == 0)
        #expect(playlists[1].duration == 0)
        #expect(playlists[1].artworkURL == nil)
        let requests = await transport.requests
        #expect(requests.count == 2)
        for (index, request) in requests.enumerated() {
            #expect(request.operationID == "GetItems")
            #expect(try collectionPath(request.request) == "/Items")
            let query = try collectionQuery(request.request)
            #expect(query["userId"] == ["user-1"])
            #expect(query["includeItemTypes"] == ["Playlist"])
            #expect(query["recursive"] == ["true"])
            #expect(query["sortBy"] == ["DateCreated"])
            #expect(query["sortOrder"] == ["Descending"])
            #expect(query["fields"] == ["ChildCount", "DateCreated", "CumulativeRunTimeTicks", "CanDelete"])
            #expect(query["startIndex"] == [String(index)])
        }
    }

    @Test(arguments: [false, true])
    func playlistPreservesDuplicateSongsAndEntryIds(canDelete: Bool) async throws {
        let transport = JellyfinCollectionsTransport { request, operationID in
            if operationID == "GetItem" {
                return .json("{\"Id\":\"playlist-1\",\"Name\":\"Roads\",\"ChildCount\":2,\"CanDelete\":\(canDelete)}")
            }
            if try collectionQuery(request)["startIndex"] == ["0"] {
                return .json(
                    #"{"Items":[{"Id":"song-1","PlaylistItemId":"entry-a","Name":"Song","UserData":{"PlayCount":7,"IsFavorite":true},"MediaSources":[{"Container":"flac","Bitrate":900000}]}],"TotalRecordCount":2}"#
                )
            }
            return .json(#"{"Items":[{"Id":"song-1","PlaylistItemId":"entry-b","Name":"Song"}],"TotalRecordCount":2}"#)
        }
        let detail = try await JellyfinLibrary(connection: connection(), transport: transport).playlist(
            id: "playlist-1")
        #expect(detail.summary.id == "playlist-1")
        #expect(detail.entries.map(\.id) == ["entry-a", "entry-b"])
        #expect(detail.entries.map(\.song.id) == ["song-1", "song-1"])
        #expect(detail.canEdit == canDelete)
        #expect(detail.entries.first?.song.playCount == 7)
        #expect(detail.entries.first?.song.isFavorite == true)
        #expect(detail.entries.first?.song.track.container == "flac")
        #expect(detail.entries.first?.song.track.bitrate == 900_000)
        let requests = await transport.requests
        let item = try #require(requests.first { $0.operationID == "GetItem" })
        #expect(try collectionPath(item.request) == "/Items/playlist-1")
        #expect(try collectionQuery(item.request)["userId"] == ["user-1"])
        let entryRequests = requests.filter { $0.operationID == "GetPlaylistItems" }
        #expect(entryRequests.count == 2)
        for (index, request) in entryRequests.enumerated() {
            #expect(try collectionPath(request.request) == "/Playlists/playlist-1/Items")
            let query = try collectionQuery(request.request)
            #expect(query["userId"] == ["user-1"])
            #expect(query["fields"] == ["MediaSources"])
            #expect(query["enableUserData"] == ["true"])
            #expect(query["startIndex"] == [String(index)])
        }
    }

    @Test func playlistWithoutPermissionIsReadOnly() async throws {
        let transport = JellyfinCollectionsTransport { _, operationID in
            .json(operationID == "GetItem" ? #"{"Id":"playlist-1"}"# : #"{"Items":[],"TotalRecordCount":0}"#)
        }
        let playlist = try await JellyfinLibrary(connection: connection(), transport: transport).playlist(
            id: "playlist-1")
        #expect(!playlist.canEdit)
        #expect(playlist.entries.isEmpty)
    }

    @Test func playlistRejectsMissingEntryIds() async throws {
        let transport = JellyfinCollectionsTransport { _, operationID in
            .json(
                operationID == "GetItem"
                    ? #"{"Id":"playlist-1"}"# : #"{"Items":[{"Id":"song-1"}],"TotalRecordCount":1}"#)
        }
        await #expect(throws: (any Error).self) {
            _ = try await JellyfinLibrary(connection: connection(), transport: transport).playlist(id: "playlist-1")
        }
    }

    @Test(arguments: SongSort.allCases)
    func songsSendEverySortAndMapListenerMetadata(sort: SongSort) async throws {
        let transport = JellyfinCollectionsTransport { _, _ in
            .json(
                #"{"Items":[{"Id":"song-1","Name":"Northbound","Artists":["Juno Reyes","Ada Mirren"],"ArtistItems":[{"Id":"artist-1"}],"AlbumArtists":[{"Id":"album-artist","Name":"Juno Reyes"}],"AlbumArtist":"Juno Reyes","Album":"Open Roads","AlbumId":"album-1","AlbumPrimaryImageTag":"cover","ParentIndexNumber":2,"IndexNumber":3,"RunTimeTicks":2052500000,"NormalizationGain":-3.25,"UserData":{"PlayCount":14,"IsFavorite":true},"MediaSources":[{"Container":"flac","Bitrate":2304000}]}],"TotalRecordCount":98}"#
            )
        }
        let result = try await JellyfinLibrary(connection: connection(), transport: transport).songs(
            sort: sort, startIndex: 20, limit: 40)
        #expect(result.total == 98)
        let song = try #require(result.songs.first)
        #expect(song.id == "song-1")
        #expect(song.track.title == "Northbound")
        #expect(song.track.artist == "Juno Reyes & Ada Mirren")
        #expect(song.track.artistId == "artist-1")
        #expect(song.track.albumId == "album-1")
        #expect(song.track.discNumber == 2)
        #expect(song.track.trackNumber == 3)
        #expect(song.track.duration == 205.25)
        #expect(song.track.container == "flac")
        #expect(song.track.bitrate == 2_304_000)
        #expect(song.track.trackGain == -3.25)
        #expect(song.playCount == 14)
        #expect(song.isFavorite)
        #expect(song.featuring == ["Ada Mirren"])
        #expect(song.isExplicit == nil)
        let requests = await transport.requests
        let request = try #require(requests.first)
        #expect(request.operationID == "GetItems")
        #expect(try collectionPath(request.request) == "/Items")
        let query = try collectionQuery(request.request)
        #expect(query["userId"] == ["user-1"])
        #expect(query["includeItemTypes"] == ["Audio"])
        #expect(query["recursive"] == ["true"])
        #expect(query["enableUserData"] == ["true"])
        #expect(query["fields"] == ["MediaSources"])
        #expect(query["startIndex"] == ["20"])
        #expect(query["limit"] == ["40"])
        let expected: [String]
        switch sort {
        case .title: expected = ["Name", "Album", "SortName"]
        case .artist: expected = ["AlbumArtist", "Album", "ParentIndexNumber", "IndexNumber"]
        case .album: expected = ["Album", "ParentIndexNumber", "IndexNumber"]
        case .recentlyAdded: expected = ["DateCreated"]
        case .mostPlayed: expected = ["PlayCount"]
        }
        #expect(query["sortBy"] == expected)
        #expect(query["sortOrder"] == [sort == .recentlyAdded || sort == .mostPlayed ? "Descending" : "Ascending"])
    }

    @Test func playableTrackFallsBackToAlbumArtistIdentity() throws {
        let item = try JSONDecoder().decode(
            Components.Schemas.BaseItemDto.self,
            from: Data(#"{"Id":"song-1","AlbumArtists":[{"Id":"album-artist"}]}"#.utf8))
        let track = try JellyfinLibrary(connection: connection()).playableTrack(from: item)
        #expect(track.artistId == "album-artist")
    }

    @Test func decadeSendsAllTenYearsAndMapsAlbums() async throws {
        let transport = JellyfinCollectionsTransport { _, _ in
            .json(
                #"{"Items":[{"Id":"album-1","Name":"Open Roads","AlbumArtists":[{"Name":"Juno Reyes"}],"ProductionYear":1997,"DateCreated":"2026-10-01T12:00:00Z","ImageTags":{"Primary":"album-cover"}}],"TotalRecordCount":41}"#
            )
        }
        let result = try await JellyfinLibrary(connection: connection(), transport: transport).albums(
            in: Decade(startYear: 1990), startIndex: 15, limit: 30)
        #expect(result.total == 41)
        let album = try #require(result.albums.first)
        #expect(album.title == "Open Roads")
        #expect(album.artist == "Juno Reyes")
        #expect(album.year == 1997)
        #expect(album.dateAdded != nil)
        #expect(album.artworkURL?.path == "/jellyfin/Items/album-1/Images/Primary")
        let requests = await transport.requests
        let request = try #require(requests.first)
        #expect(request.operationID == "GetItems")
        #expect(try collectionPath(request.request) == "/Items")
        let query = try collectionQuery(request.request)
        #expect(query["userId"] == ["user-1"])
        #expect(query["includeItemTypes"] == ["MusicAlbum"])
        #expect(query["recursive"] == ["true"])
        #expect(query["years"] == (1990...1999).map { String($0) })
        #expect(query["sortBy"] == ["ProductionYear", "SortName"])
        #expect(query["sortOrder"] == ["Descending", "Ascending"])
        #expect(query["startIndex"] == ["15"])
        #expect(query["limit"] == ["30"])
    }

    @Test func missingTotalFallsBackToPageSize() async throws {
        let transport = JellyfinCollectionsTransport { _, _ in .json(#"{"Items":[{"Id":"item-1"}]}"#) }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        #expect(try await library.artists(startIndex: 0, limit: 10).total == 1)
        #expect(try await library.songs(startIndex: 0, limit: 10).total == 1)
        #expect(try await library.albums(in: Decade(startYear: 2000), startIndex: 0, limit: 10).total == 1)
    }

    @Test func invalidPagesNeverSendRequests() async throws {
        let transport = JellyfinCollectionsTransport { _, _ in .json(#"{"Items":[]}"#) }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        for (startIndex, limit) in [(-1, 10), (0, 0), (Int.max, 10), (0, Int.max)] {
            await #expect(throws: (any Error).self) {
                _ = try await library.artists(startIndex: startIndex, limit: limit)
            }
            await #expect(throws: (any Error).self) {
                _ = try await library.songs(startIndex: startIndex, limit: limit)
            }
            await #expect(throws: (any Error).self) {
                _ = try await library.albums(in: Decade(startYear: 1990), startIndex: startIndex, limit: limit)
            }
        }
        await #expect(throws: (any Error).self) {
            _ = try await library.albums(in: Decade(startYear: Int.max), startIndex: 0, limit: 10)
        }
        let requests = await transport.requests
        #expect(requests.isEmpty)
    }

    @Test func favoritesMarkAndUnmarkForTheListener() async throws {
        let transport = JellyfinCollectionsTransport { _, _ in .json(#"{"IsFavorite":true}"#) }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        try await library.setFavorite(true, itemId: "song-1")
        try await library.setFavorite(false, itemId: "song-1")
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["MarkFavoriteItem", "UnmarkFavoriteItem"])
        #expect(requests.map(\.request.method) == [.post, .delete])
        for request in requests {
            #expect(try collectionPath(request.request) == "/UserFavoriteItems/song-1")
            #expect(try collectionQuery(request.request)["userId"] == ["user-1"])
        }
    }

    @Test func playlistEditingUsesSongIdsForAddingAndEntryIdsForRemoval() async throws {
        let transport = JellyfinCollectionsTransport { _, _ in .noContent }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        try await library.add(["song-1", "song-2"], toPlaylist: "playlist-1")
        try await library.remove(entryIds: ["entry-a", "entry-b"], fromPlaylist: "playlist-1")
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["AddItemToPlaylist", "RemoveItemFromPlaylist"])
        #expect(requests.map(\.request.method) == [.post, .delete])
        for request in requests {
            #expect(try collectionPath(request.request) == "/Playlists/playlist-1/Items")
            #expect(request.request.headerFields[.authorization] == connection().authorization)
        }
        let add = try #require(requests.first)
        #expect(try collectionQuery(add.request)["ids"] == ["song-1", "song-2"])
        #expect(try collectionQuery(add.request)["userId"] == ["user-1"])
        let remove = try #require(requests.last)
        #expect(try collectionQuery(remove.request)["entryIds"] == ["entry-a", "entry-b"])
        // The generated remove operation has no userId parameter; authentication identifies the user.
        #expect(try collectionQuery(remove.request)["userId"] == nil)
    }

    @Test func createPlaylistPostsAudioBodyThenFetchesSummary() async throws {
        let transport = JellyfinCollectionsTransport { _, operationID in
            .json(operationID == "CreatePlaylist" ? #"{"Id":"playlist-1"}"# : collectionPlaylistFixture)
        }
        let summary = try await JellyfinLibrary(connection: connection(), transport: transport).createPlaylist(
            named: "Open Roads", itemIds: ["song-1", "song-2"])
        #expect(summary.id == "playlist-1")
        #expect(summary.name == "Open Roads")
        #expect(summary.songCount == 2)
        #expect(summary.duration == 215.25)
        #expect(summary.artworkURL?.path == "/jellyfin/Items/playlist-1/Images/Primary")
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["CreatePlaylist", "GetItem"])
        let create = try #require(requests.first)
        #expect(create.request.method == .post)
        #expect(try collectionPath(create.request) == "/Playlists")
        let body = try JSONDecoder().decode(Components.Schemas.CreatePlaylistDto.self, from: create.body)
        #expect(body.name == "Open Roads")
        #expect(body.ids == ["song-1", "song-2"])
        #expect(body.userId == "user-1")
        #expect(body.mediaType?.value1 == .audio)
        let fetch = try #require(requests.last)
        #expect(fetch.request.method == .get)
        #expect(try collectionPath(fetch.request) == "/Items/playlist-1")
        #expect(try collectionQuery(fetch.request)["userId"] == ["user-1"])
    }

    @Test func createPlaylistRejectsMissingResultId() async throws {
        let transport = JellyfinCollectionsTransport { _, _ in .json(#"{}"#) }
        await #expect(throws: (any Error).self) {
            _ = try await JellyfinLibrary(connection: connection(), transport: transport).createPlaylist(
                named: "Roads", itemIds: [])
        }
        let requests = await transport.requests
        #expect(requests.map(\.operationID) == ["CreatePlaylist"])
    }

    @Test func mutationFailuresAreNotSilentlyAccepted() async throws {
        let transport = JellyfinCollectionsTransport { _, _ in .init(status: .forbidden, json: #"{}"#) }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        await #expect(throws: (any Error).self) { try await library.setFavorite(true, itemId: "song-1") }
        await #expect(throws: (any Error).self) { try await library.setFavorite(false, itemId: "song-1") }
        await #expect(throws: (any Error).self) { try await library.add(["song-1"], toPlaylist: "playlist-1") }
        await #expect(throws: (any Error).self) {
            try await library.remove(entryIds: ["entry-a"], fromPlaylist: "playlist-1")
        }
        await #expect(throws: (any Error).self) { _ = try await library.createPlaylist(named: "Roads", itemIds: []) }
    }
}

private func collectionQuery(_ url: URL) -> [String: [String]] {
    var values: [String: [String]] = [:]
    for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
        values[item.name, default: []].append(item.value ?? "")
    }
    return values
}

private func collectionRequestURL(_ request: HTTPRequest) throws -> URL {
    let path = try #require(request.path)
    return try #require(URL(string: "https://music.example" + path))
}

private func collectionQuery(_ request: HTTPRequest) throws -> [String: [String]] {
    collectionQuery(try collectionRequestURL(request))
}

private func collectionPath(_ request: HTTPRequest) throws -> String {
    try collectionRequestURL(request).path
}

private actor JellyfinCollectionsTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let body: Data
        let operationID: String
    }

    struct Reply: Sendable {
        let status: HTTPResponse.Status
        let json: String?

        static func json(_ json: String) -> Self { .init(status: .ok, json: json) }
        static var noContent: Self { .init(status: .noContent, json: nil) }
    }

    private(set) var requests: [RecordedRequest] = []
    private let reply: @Sendable (HTTPRequest, String) throws -> Reply

    init(reply: @escaping @Sendable (HTTPRequest, String) throws -> Reply) {
        self.reply = reply
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let data: Data
        if let body {
            data = try await Data(collecting: body, upTo: 1_000_000)
        } else {
            data = Data()
        }
        requests.append(RecordedRequest(request: request, body: data, operationID: operationID))
        let reply = try reply(request, operationID)
        var response = HTTPResponse(status: reply.status)
        if let json = reply.json {
            response.headerFields[.contentType] = "application/json"
            return (response, HTTPBody(Data(json.utf8)))
        }
        return (response, nil)
    }
}

private let collectionPlaylistFixture =
    #"{"Id":"playlist-1","Name":"Open Roads","ChildCount":2,"RunTimeTicks":2152500000,"DateCreated":"2026-10-01T12:00:00Z","ImageTags":{"Primary":"playlist-cover"}}"#

private let collectionArtistAlbumsFixture = #"""
    {"Items":[
      {"Id":"new","Name":"New Roads","ProductionYear":2026,"PremiereDate":"2026-03-06T00:00:00Z","Genres":["Folk","Folk","Rock"],"ImageTags":{"Primary":"new-cover"}},
      {"Id":"old","Name":"Old Roads","ProductionYear":2025,"Genres":["Folk","Ambient"]},
      {"Id":"older","Name":"Older Roads","ProductionYear":2024,"Genres":["Folk"]}
    ],"TotalRecordCount":3}
    """#

private let collectionArtistSongsFixture = #"""
    {"Items":[
      {"Id":"missing-rating","AlbumId":"new","IndexNumber":1},
      {"Id":"unplayed-low","AlbumId":"new","IndexNumber":1,"CommunityRating":2},
      {"Id":"unplayed-old","AlbumId":"old","IndexNumber":1,"CommunityRating":5},
      {"Id":"old-tie","AlbumId":"old","IndexNumber":1,"CommunityRating":8,"UserData":{"PlayCount":4}},
      {"Id":"new-disc","AlbumId":"new","ParentIndexNumber":2,"IndexNumber":1,"CommunityRating":8,"UserData":{"PlayCount":4}},
      {"Id":"new-second","AlbumId":"new","ParentIndexNumber":1,"IndexNumber":2,"CommunityRating":8,"UserData":{"PlayCount":4}},
      {"Id":"unplayed-new2","AlbumId":"new","IndexNumber":2,"CommunityRating":5,"UserData":{"PlayCount":0}},
      {"Id":"unplayed-new1","AlbumId":"new","IndexNumber":1,"CommunityRating":5},
      {"Id":"most","AlbumId":"old","IndexNumber":8,"CommunityRating":1,"ArtistItems":[{"Id":"artist-1"}],"UserData":{"PlayCount":20,"IsFavorite":true}},
      {"Id":"new-first","AlbumId":"new","ParentIndexNumber":1,"IndexNumber":1,"CommunityRating":8,"UserData":{"PlayCount":4}},
      {"Id":"unplayed-rated","AlbumId":"old","IndexNumber":3,"CommunityRating":7},
      {"Id":"rated","AlbumId":"new","IndexNumber":5,"CommunityRating":9,"UserData":{"PlayCount":4}}
    ],"TotalRecordCount":12}
    """#
