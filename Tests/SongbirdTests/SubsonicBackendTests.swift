import CryptoKit
import Foundation
import PlaybackEngine
import SongbirdModels
import SubsonicAPI
import Testing

@testable import ServerKit

#if canImport(DesignSystem)
import DesignSystem
#endif

struct SubsonicBackendTests {
    /// Navidrome sends a music folder's id as a number; read as text only, the app took the server for unreachable.
    @Test func aMusicFoldersIdReadsAsANumberOrAsText() throws {
        let number = try JSONDecoder().decode(MusicFolder.self, from: Data(#"{"id":1,"name":"Music Library"}"#.utf8))
        #expect(number.id == "1" && number.name == "Music Library")
        let text = try JSONDecoder().decode(MusicFolder.self, from: Data(#"{"id":"f-2"}"#.utf8))
        #expect(text.id == "f-2" && text.name == nil)
    }

    @Test func browseMapsArtistsAlbumsAndSongMetadata() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))

        let artists = try await library.artists(startIndex: 0, limit: 10)
        let albums = try await library.albums(sort: .title, startIndex: 0, limit: 10)
        let album = try await library.album(id: "album-1", includesMoreFromArtist: false)
        let detail = try await library.songDetail(id: "song-1")

        let artist = try #require(artists.artists.first)
        #expect(artist.id == "artist-1")
        #expect(artist.name == "Juno Reyes")
        #expect(artist.albumCount == 1)
        #expect(query(artist.artworkURL)["id"] == ["artist-cover"])
        let summary = try #require(albums.albums.first)
        #expect(summary.id == "album-1")
        #expect(summary.title == "Open Roads")
        #expect(summary.artist == "Juno Reyes")
        #expect(summary.year == 2024)
        #expect(summary.songCount == 1)
        #expect(query(summary.artworkURL)["id"] == ["album-cover"])
        #expect(album.summary.id == "album-1")
        #expect(album.songCount == 1)
        #expect(album.totalDuration == 205)
        let song = try #require(album.tracks.first)
        #expect(song.id == "song-1")
        #expect(song.track.title == "Northbound")
        #expect(song.track.artist == "Juno Reyes & Ada Mirren")
        #expect(song.track.artistId == "artist-1")
        #expect(song.track.album == "Open Roads")
        #expect(song.track.albumId == "album-1")
        #expect(song.track.duration == 205)
        #expect(song.track.trackNumber == 3)
        #expect(song.track.discNumber == 2)
        #expect(song.track.container == "flac")
        #expect(song.track.bitrate == 921_000)
        #expect(song.playCount == 14)
        #expect(song.isFavorite)
        #expect(song.isExplicit == true)
        #expect(query(song.track.artworkURL)["id"] == ["song-cover"])
        #expect(detail.song.id == "song-1")
        #expect(detail.song.isExplicit == true)
        #expect(query(detail.song.track.artworkURL)["id"] == ["song-cover"])
        #expect(detail.trackNumber == 3)
        #expect(detail.discNumber == 2)
        #expect(detail.duration == 205)
        #expect(detail.quality.bitDepth == 24)
        #expect(detail.quality.sampleRate == 96_000)
        #expect(detail.quality.bitrate == 921_000)
    }

    /// Navidrome's own spelling of "nothing known": a zero bit depth on a lossy file, and zero gains with peaks of
    /// one on a file without ReplayGain tags. Neither is a measurement to show.
    @Test func aLossyUntaggedSongShowsNoBitDepthAndNoGain() async throws {
        let song =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","song":{"id":"song-9","title":"Feijão","artist":"Dr. Quandary","album":"netBloc Vol. 42","albumId":"album-9","suffix":"mp3","bitRate":192,"bitDepth":0,"samplingRate":44100,"channelCount":2,"replayGain":{"trackGain":0,"albumGain":0,"trackPeak":1,"albumPeak":1}}}}"#
        let library = SubsonicLibrary(
            connection: connection(transport: SubsonicFixtureTransport(responses: ["getSong": song])))

        let detail = try await library.songDetail(id: "song-9")

        #expect(detail.quality.codec == "mp3" && !detail.quality.isLossless)
        #expect(detail.quality.bitDepth == nil)
        #expect(detail.quality.sampleRate == 44_100)
        #expect(detail.quality.bitrate == 192_000)
        #expect(detail.song.track.trackGain == nil && detail.song.track.albumGain == nil)
        #expect(detail.song.track.trackPeak == nil && detail.song.track.albumPeak == nil)
        #expect(detail.loudness == nil)

        let measured =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","song":{"id":"song-8","title":"Measured","suffix":"flac","bitDepth":16,"samplingRate":44100,"replayGain":{"trackGain":0,"albumGain":-6.5,"trackPeak":0.98,"albumPeak":1}}}}"#
        let other = SubsonicLibrary(
            connection: connection(transport: SubsonicFixtureTransport(responses: ["getSong": measured])))
        let kept = try await other.songDetail(id: "song-8")
        #expect(kept.song.track.trackGain == 0 && kept.song.track.albumGain == -6.5)
        #expect(kept.song.track.trackPeak == 0.98 && kept.song.track.albumPeak == 1)
        #expect(kept.quality.bitDepth == 16)
    }

    @Test func songCatalogPagesPastFiveHundredBeforeSortingTheRequestedSlice() async throws {
        let transport = SubsonicCatalogTransport(catalog: .paged)
        let library = SubsonicLibrary(connection: connection(transport: transport))

        let result = try await library.songs(sort: .title, startIndex: 0, limit: 3)

        #expect(result.total == 501)
        #expect(result.songs.map(\.id) == ["song-0", "song-1", "song-2"])
        #expect(result.songs.map(\.track.title) == ["Song 000", "Song 001", "Song 002"])
        let requests = await transport.requests
        let searches = requests.filter { $0.endpoint == "search3" }
        // The short page isn't taken for the end; the empty one after it is.
        #expect(searches.map { $0.query["songOffset"] } == [["0"], ["500"], ["501"]])
        for request in searches {
            #expect(request.query["query"] == [""])
            #expect(request.query["songCount"] == ["500"])
            #expect(request.query["artistCount"] == ["0"])
            #expect(request.query["albumCount"] == ["0"])
        }
    }

    @Test func songCatalogMergesOverlappingSelectedFoldersWithoutRejectingTheirOverlap() async throws {
        let transport = SubsonicCatalogTransport(catalog: .overlappingFolders)
        let connection = SubsonicConnection(
            baseURL: URL(string: "https://music.example/music")!, username: "listener",
            credentials: .password("fixture-password"), musicFolderIds: ["one", "two"], transport: transport
        )
        let library = SubsonicLibrary(connection: connection)

        let result = try await library.songs(sort: .title, startIndex: 0, limit: 10)

        #expect(result.total == 2)
        #expect(result.songs.map(\.id) == ["common", "first"])
        let requests = await transport.requests
        let searches = requests.filter { $0.endpoint == "search3" }
        #expect(searches.map { $0.query["musicFolderId"] } == [["one"], ["one"], ["two"], ["two"]])
        #expect(searches.map { $0.query["songOffset"] } == [["0"], ["2"], ["0"], ["1"]])
        #expect(searches.allSatisfy { $0.query["query"] == [""] })
    }

    @Test func unavailableEmptySearchFallsBackToAlbumSongCatalogs() async throws {
        let transport = SubsonicCatalogTransport(catalog: .albumFallback)
        let library = SubsonicLibrary(connection: connection(transport: transport))

        let result = try await library.songs(sort: .title, startIndex: 0, limit: 10)

        #expect(result.total == 3)
        #expect(result.songs.map(\.id) == ["alpha", "shared", "charlie"])
        #expect(result.songs.map(\.track.title) == ["Alpha", "Bravo", "Charlie"])
        let requests = await transport.requests
        let searches = requests.filter { $0.endpoint == "search3" }
        #expect(searches.count == 1)
        #expect(searches.first?.query["query"] == [""])
        let albumLists = requests.filter { $0.endpoint == "getAlbumList2" }
        // This server ignores the offset; the page that repeats the first one ends the list.
        #expect(albumLists.map { $0.query["offset"] } == [["0"], ["2"]])
        #expect(albumLists.first?.query["type"] == ["alphabeticalByName"])
        #expect(albumLists.first?.query["size"] == ["500"])
        let albums = requests.filter { $0.endpoint == "getAlbum" }
        #expect(albums.count == 2)
        #expect(Set(albums.compactMap { $0.query["id"]?.first }) == ["album-a", "album-b"])
    }

    @Test func searchMergesSeparateResultKindsWithoutServiceSources() async throws {
        let transport = SubsonicFixtureTransport()
        let library: any MusicLibraryClient = connection(transport: transport).musicLibrary

        let results = try await library.search("Northbound", limit: 10)

        #expect(Set(results.merged.map(\.id)) == ["artist-artist-1", "album-album-1", "song-song-1"])
        #expect(results.sources.isEmpty)
        let requests = await transport.requests
        let search = try #require(requests.first { $0.endpoint == "search3" })
        #expect(search.query["query"] == ["Northbound"])
        let song = try #require(
            results.merged.compactMap { hit -> LibraryTrack? in
                guard case .song(let song) = hit else { return nil }
                return song
            }.first)
        #expect(song.track.duration == 205)
        #expect(song.isExplicit == true)
        #expect(query(song.track.artworkURL)["id"] == ["song-cover"])
    }

    @Test func artworkUsesTheReportedCoverArtIdentityAndRequestedSize() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))
        let url = try #require(library.artworkURL(itemId: "song-1", tag: "song-cover", width: 320))
        let values = query(url)

        #expect(url.path == "/music/rest/getCoverArt.view")
        #expect(values["id"] == ["song-cover"])
        #expect(values["size"] == ["320"])
        #expect(values["u"] == ["listener"])
        #expect(values["t"]?.first?.count == 32)
        #expect(values["s"]?.first?.isEmpty == false)
        #expect(values["p"] == nil)
        #expect(library.artworkURL(itemId: "song-1", tag: nil, width: 320) == nil)
    }

    #if canImport(DesignSystem)
    @Test func independentlySignedArtworkSharesCacheIdentityByCoverAndSize() throws {
        let firstLibrary = SubsonicLibrary(connection: connection(transport: SubsonicFixtureTransport()))
        let secondLibrary = SubsonicLibrary(connection: connection(transport: SubsonicFixtureTransport()))
        let firstArtwork = firstLibrary.artworkURL(itemId: "song-1", tag: "song-cover", width: 320)
        let secondArtwork = secondLibrary.artworkURL(itemId: "song-1", tag: "song-cover", width: 320)
        let otherArtwork = secondLibrary.artworkURL(itemId: "song-2", tag: "other-cover", width: 320)
        let largerArtwork = secondLibrary.artworkURL(itemId: "song-1", tag: "song-cover", width: 640)
        let first = try #require(firstArtwork)
        let second = try #require(secondArtwork)
        let other = try #require(otherArtwork)
        let larger = try #require(largerArtwork)

        #expect(first != second)
        #expect(query(first)["s"] != query(second)["s"])
        #expect(ArtworkCacheIdentity.url(for: first) == ArtworkCacheIdentity.url(for: second))
        #expect(ArtworkCacheIdentity.url(for: first) != ArtworkCacheIdentity.url(for: other))
        #expect(ArtworkCacheIdentity.url(for: first) != ArtworkCacheIdentity.url(for: larger))
        let identity = ArtworkCacheIdentity.url(for: first)
        #expect(identity.path(percentEncoded: false) == "/music/rest/getCoverArt.view")
        #expect(query(identity) == ["id": ["song-cover"], "size": ["320"]])
        for url in [first, second] {
            let values = query(url)
            let salt = try #require(values["s"]?.first)
            let token = try #require(values["t"]?.first)
            let expected = Insecure.MD5.hash(data: Data(("fixture-password" + salt).utf8))
                .map { String(format: "%02x", $0) }.joined()
            #expect(salt.count == 16)
            #expect(salt.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
            #expect(token.count == 32)
            #expect(token == expected)
            #expect(values["p"] == nil)
            #expect(values["password"] == nil)
            #expect(!url.absoluteString.contains("fixture-password"))
        }
    }
    #endif

    @Test func starsUseArtistAndAlbumParametersInsteadOfSongIDs() async throws {
        let transport = SubsonicFixtureTransport()
        let library: any MusicLibraryFavorites = SubsonicLibrary(connection: connection(transport: transport))

        for favorite in [true, false] {
            try await library.setFavorite(favorite, itemId: "artist-1", kind: .artist)
            try await library.setFavorite(favorite, itemId: "album-1", kind: .album)
            try await library.setFavorite(favorite, itemId: "song-1", kind: .song)
        }

        let requests = await transport.requests
        #expect(!requests.contains { ["getSong", "getAlbum", "getArtist"].contains($0.endpoint) })
        for endpoint in ["star", "unstar"] {
            let edits = requests.filter { $0.endpoint == endpoint }
            #expect(edits.count == 3)
            let artist = try #require(edits.first { $0.query["artistId"] == ["artist-1"] })
            #expect(artist.query["id"] == nil)
            #expect(artist.query["albumId"] == nil)
            let album = try #require(edits.first { $0.query["albumId"] == ["album-1"] })
            #expect(album.query["id"] == nil)
            #expect(album.query["artistId"] == nil)
            let song = try #require(edits.first { $0.query["id"] == ["song-1"] })
            #expect(song.query["artistId"] == nil)
            #expect(song.query["albumId"] == nil)
        }
    }

    @Test func starredItemsMapEveryKindAndOrderBySavedDate() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))

        let page = try await library.savedItemsPage(startIndex: 0, limit: 10)
        let favorites = try await library.favoriteSongs(startIndex: 0, limit: 10)
        let recent = try await library.recentlySaved(limit: 2)
        let middle = try await library.savedItemsPage(startIndex: 1, limit: 2)

        #expect(page.items.map(\.id) == ["album-album-1", "artist-artist-1", "song-song-1", "song-song-undated"])
        #expect(page.total == 4)
        #expect(page.nextStartIndex == 4)
        #expect(recent.map(\.id) == ["album-album-1", "artist-artist-1"])
        #expect(middle.items.map(\.id) == ["artist-artist-1", "song-song-1"])
        #expect(middle.total == 4)
        #expect(middle.nextStartIndex == 3)
        let albums = page.items.compactMap { hit -> AlbumSummary? in
            guard case .album(let album) = hit else { return nil }
            return album
        }
        let artists = page.items.compactMap { hit -> ArtistSummary? in
            guard case .artist(let artist) = hit else { return nil }
            return artist
        }
        let album = try #require(albums.first)
        #expect(album.title == "Open Roads")
        #expect(album.songCount == 1)
        #expect(query(album.artworkURL)["id"] == ["album-cover"])
        let artist = try #require(artists.first)
        #expect(artist.name == "Juno Reyes")
        #expect(query(artist.artworkURL)["id"] == ["artist-cover"])
        #expect(favorites.total == 2)
        #expect(favorites.songs.map(\.id) == ["song-1", "song-undated"])
        #expect(favorites.songs.allSatisfy { $0.isFavorite })
        let song = try #require(favorites.songs.first)
        #expect(song.track.duration == 205)
        #expect(song.track.trackNumber == 3)
        #expect(song.track.discNumber == 2)
        #expect(song.isExplicit == true)
        #expect(query(song.track.artworkURL)["id"] == ["song-cover"])
        let requests = await transport.requests
        // A Subsonic server says when each star was set; "Recently favorited" orders by it.
        #expect(song.favoritedAt == ISO8601DateFormatter().date(from: "2024-04-13T00:00:00Z"))
        #expect(favorites.songs.last?.favoritedAt == nil)
        #expect(requests.contains { $0.endpoint == "getStarred2" })
        #expect(!requests.contains { $0.endpoint == "getStarred" })
    }

    @Test func suppliedKindsRouteTheSameOpaqueItemIDToEachEndpoint() async throws {
        let playlist =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","playlist":{"id":"shared","name":"Shared playlist","songCount":0,"duration":0}}}"#
        let transport = SubsonicFixtureTransport(responses: [
            "getSong": SubsonicFixtureJSON.song.replacingOccurrences(of: "song-1", with: "shared"),
            "getAlbum": SubsonicFixtureJSON.album.replacingOccurrences(of: "album-1", with: "shared"),
            "getArtist": SubsonicFixtureJSON.artist.replacingOccurrences(of: "artist-1", with: "shared"),
            "getPlaylist": playlist,
        ])
        let library: any MusicLibraryBrowsing = SubsonicLibrary(connection: connection(transport: transport))

        let song = try await library.item(id: "shared", kind: .song)
        let album = try await library.item(id: "shared", kind: .album)
        let artist = try await library.item(id: "shared", kind: .artist)
        let list = try await library.item(id: "shared", kind: .playlist)

        #expect([song.id, album.id, artist.id, list.id] == Array(repeating: "shared", count: 4))
        #expect(song.isFavorite)
        #expect(!album.isFavorite)
        #expect(!artist.isFavorite)
        #expect(!list.isFavorite)
        #expect(song.albumArtist?.id == "artist-1")
        #expect(album.albumArtist?.id == "artist-1")
        #expect(artist.albumArtist == nil)
        #expect(list.albumArtist == nil)
        let requests = await transport.requests
        let lookups = requests.filter { ["getSong", "getAlbum", "getArtist", "getPlaylist"].contains($0.endpoint) }
        #expect(lookups.map(\.endpoint) == ["getSong", "getAlbum", "getArtist", "getPlaylist"])
        #expect(lookups.allSatisfy { $0.query["id"] == ["shared"] })
    }

    @Test func suppliedKindsFavoriteAnOpaqueIDWithoutMetadataGuessing() async throws {
        let transport = SubsonicFixtureTransport()
        let library: any MusicLibraryFavorites = SubsonicLibrary(connection: connection(transport: transport))

        try await library.setFavorite(true, itemId: "shared", kind: .song)
        try await library.setFavorite(true, itemId: "shared", kind: .album)
        try await library.setFavorite(true, itemId: "shared", kind: .artist)
        try await expectLibraryError(.unsupportedOperation) {
            try await library.setFavorite(true, itemId: "shared", kind: .playlist)
        }

        let requests = await transport.requests
        #expect(!requests.contains { ["getSong", "getAlbum", "getArtist", "getPlaylist"].contains($0.endpoint) })
        let stars = requests.filter { $0.endpoint == "star" }
        #expect(stars.count == 3)
        #expect(stars.map { $0.query["id"] } == [["shared"], nil, nil])
        #expect(stars.map { $0.query["albumId"] } == [nil, ["shared"], nil])
        #expect(stars.map { $0.query["artistId"] } == [nil, nil, ["shared"]])
    }

    @Test func playlistCreationDoesNotRetryAnAmbiguousServerFailure() async throws {
        let transport = SubsonicFixtureTransport(statusCodes: ["createPlaylist": 500])
        let library = SubsonicLibrary(connection: connection(transport: transport))

        do {
            _ = try await library.createPlaylist(named: "Road trip", itemIds: ["song-1"])
            Issue.record("Expected the server failure to be returned")
        } catch let error as SwiftSonicError {
            guard case .httpError(let status, _, _) = error else {
                Issue.record("Expected an HTTP error")
                return
            }
            #expect(status == 500)
        }

        let requests = await transport.requests
        #expect(requests.filter { $0.endpoint == "createPlaylist" }.count == 1)
    }

    @Test func similarTracksResolveTheSongsArtistAndExcludeTheSeedSong() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))

        let songs = try await library.similarTracks(to: "song-1", limit: 2)

        #expect(songs.map(\.id) == ["song-2", "song-3"])
        #expect(!songs.contains { $0.id == "song-1" })
        #expect(songs.first?.duration == 180)
        #expect(query(songs.first?.artworkURL)["id"] == ["recommendation-cover"])
        let requests = await transport.requests
        let lookup = try #require(requests.firstIndex { $0.endpoint == "getSong" })
        let recommendations = try #require(requests.firstIndex { $0.endpoint == "getSimilarSongs2" })
        #expect(lookup < recommendations)
        #expect(requests[lookup].query["id"] == ["song-1"])
        #expect(requests[recommendations].query["id"] == ["artist-1"])
        #expect(requests[recommendations].query["count"] == ["3"])
    }

    /// How songs sound says more than their artist: the server that compares it is asked for that first and alone.
    @Test func songsThatSoundAlikeComeBeforeTheArtistsOwn() async throws {
        let transport = SubsonicFixtureTransport(responses: [
            "getOpenSubsonicExtensions": SubsonicFixtureJSON.sonicExtensions,
            "getSonicSimilarTracks": SubsonicFixtureJSON.sonicMatches,
        ])
        let library = SubsonicLibrary(connection: connection(transport: transport))

        let songs = try await library.similarTracks(to: "song-1", limit: 2)

        // Without the song itself and its copy on another album.
        #expect(songs.map(\.id) == ["sonic-1", "sonic-2"])
        let requests = await transport.requests
        let asked = try #require(requests.first { $0.endpoint == "getSonicSimilarTracks" })
        #expect(asked.query["id"] == ["song-1"] && asked.query["count"] == ["3"])
        #expect(!requests.contains { ["getSong", "getSimilarSongs2", "getRandomSongs"].contains($0.endpoint) })
    }

    @Test func aServerThatDoesNotCompareSoundIsNotAskedTo() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))

        let songs = try await library.similarTracks(to: "song-1")

        #expect(songs.map(\.id) == ["song-2", "song-3"])
        #expect(await !transport.requests.contains { $0.endpoint == "getSonicSimilarTracks" })
    }

    /// A song the plugin hasn't listened to yet, and a plugin that is down.
    @Test(arguments: [
        SubsonicFixtureJSON.noSonicMatches, SubsonicFixtureJSON.noSonicList, SubsonicFixtureJSON.notFound,
    ])
    func withoutSongsThatSoundAlikeTheArtistsFollow(answer: String) async throws {
        let transport = SubsonicFixtureTransport(responses: [
            "getOpenSubsonicExtensions": SubsonicFixtureJSON.sonicExtensions, "getSonicSimilarTracks": answer,
        ])
        let library = SubsonicLibrary(connection: connection(transport: transport))

        #expect(try await library.similarTracks(to: "song-1").map(\.id) == ["song-2", "song-3"])
    }

    @Test func anArtistNobodyKnowsLeavesTheGenre() async throws {
        let transport = SubsonicFixtureTransport(responses: [
            "getOpenSubsonicExtensions": SubsonicFixtureJSON.sonicExtensions,
            "getSonicSimilarTracks": SubsonicFixtureJSON.noSonicMatches,
            "getSimilarSongs2": SubsonicFixtureJSON.success,
            "getSong": SubsonicFixtureJSON.folkSong, "getRandomSongs": SubsonicFixtureJSON.randomSongs,
        ])
        let library = SubsonicLibrary(connection: connection(transport: transport))

        #expect(try await library.similarTracks(to: "song-1").map(\.id) == ["random-1"])
        let asked = await transport.requests.map(\.endpoint)
        #expect(Array(asked.suffix(4)) == ["getSonicSimilarTracks", "getSong", "getSimilarSongs2", "getRandomSongs"])
        #expect(await transport.requests.last?.query["genre"] == ["Folk"])
    }

    @Test func jumpBackInUsesActualPlayedDatesAndOmitsUndatedAlbums() async throws {
        let transport = SubsonicFixtureTransport(responses: ["getAlbumList2": SubsonicFixtureJSON.recentAlbums])
        let library = SubsonicLibrary(connection: connection(transport: transport))
        let recentDate = try #require(ISO8601DateFormatter().date(from: "2024-04-15T12:00:00Z"))
        let olderDate = try #require(ISO8601DateFormatter().date(from: "2024-04-14T12:00:00Z"))

        let items = try await library.homeJumpBackIn()

        #expect(items.map(\.id) == ["album-recent", "album-older"])
        #expect(items.map(\.playedAt) == [recentDate, olderDate])
        let albums = items.compactMap { item -> AlbumSummary? in
            guard case .album(let album, _) = item else { return nil }
            return album
        }
        #expect(albums.map(\.id) == ["recent", "older"])
        let requests = await transport.requests
        let request = try #require(requests.first { $0.endpoint == "getAlbumList2" })
        #expect(request.query["type"] == ["recent"])
        #expect(request.query["size"] == ["12"])
    }

    /// The server's own lists. Its most played one can hold albums nobody has played, which don't belong there.
    @Test func homeAlbumsAreTheNewestAndTheOnesReallyPlayed() async throws {
        let albums =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","albumList2":{"album":[{"id":"one","name":"One","songCount":9,"duration":1,"playCount":12},{"id":"two","name":"Two","songCount":9,"duration":1,"playCount":0},{"id":"three","name":"Three","songCount":9,"duration":1}]}}}"#
        let transport = SubsonicFixtureTransport(responses: ["getAlbumList2": albums])
        let library = SubsonicLibrary(connection: connection(transport: transport))

        #expect(try await library.homeNewestAlbums().map(\.id) == ["one", "two", "three"])
        #expect(try await library.homeMostPlayedAlbums().map(\.id) == ["one"])
        let requests = await transport.requests.filter { $0.endpoint == "getAlbumList2" }
        #expect(requests.compactMap { $0.query["type"]?.first } == ["newest", "frequent"])
    }

    @Test func repeatedPlaylistSongsHaveDistinctEntriesAndMoveByPosition() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))
        let before = try await library.playlist(id: "playlist-1")
        #expect(before.entries.map(\.song.id) == ["repeat", "middle", "repeat", "tail"])
        #expect(Set(before.entries.map(\.id)).count == 4)
        #expect(before.canEdit)
        let repeatedEntry = try #require(before.entries.dropFirst(2).first)

        try await library.move(entryId: repeatedEntry.id, inPlaylist: "playlist-1", to: 1)

        let after = try await library.playlist(id: "playlist-1")
        #expect(after.entries.map(\.song.id) == ["repeat", "repeat", "middle", "tail"])
        let requests = await transport.requests
        let replacements = requests.filter { $0.endpoint == "createPlaylist" }
        #expect(replacements.count == 1)
        #expect(replacements.first?.query["playlistId"] == ["playlist-1"])
        #expect(replacements.first?.query["songId"] == ["repeat", "repeat", "middle", "tail"])
        #expect(!requests.contains { $0.endpoint == "deletePlaylist" || $0.endpoint == "updatePlaylist" })
    }

    @Test func sequentialPlaylistMovesPreserveTheOriginalOccurrenceIDs() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))
        let before = try await library.playlist(id: "playlist-1")
        let repeated = try #require(before.entries.dropFirst(2).first)
        let tail = try #require(before.entries.last)
        #expect(repeated.song.id == "repeat")
        #expect(tail.song.id == "tail")

        try await library.move(entryId: repeated.id, inPlaylist: "playlist-1", to: 1)
        try await library.move(entryId: tail.id, inPlaylist: "playlist-1", to: 2)

        let after = try await library.playlist(id: "playlist-1")
        #expect(after.entries.map(\.song.id) == ["repeat", "repeat", "tail", "middle"])
        let movedRepeat = try #require(after.entries.dropFirst().first)
        let movedTail = try #require(after.entries.dropFirst(2).first)
        #expect(movedRepeat.id == repeated.id)
        #expect(movedTail.id == tail.id)
        let requests = await transport.requests
        let replacements = requests.filter { $0.endpoint == "createPlaylist" }
        #expect(replacements.count == 2)
        #expect(replacements.first?.query["songId"] == ["repeat", "repeat", "middle", "tail"])
        #expect(replacements.last?.query["songId"] == ["repeat", "repeat", "tail", "middle"])
    }

    @Test func playlistContinuationPagesShareOneReadAndKeepStableOccurrenceIDs() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))

        let pages = try await library.playlistEntryPages(
            id: "playlist-1", from: 0, through: 4, total: 4, limit: 2, concurrency: 3
        )

        #expect(pages.count == 2)
        #expect(pages.map { $0.entries.count } == [2, 2])
        #expect(pages.map(\.nextStartIndex) == [2, 4])
        #expect(pages.map(\.total) == [4, 4])
        let entries = pages.flatMap(\.entries)
        #expect(entries.map(\.song.id) == ["repeat", "middle", "repeat", "tail"])
        #expect(Set(entries.map(\.id)).count == 4)
        let firstRequests = await transport.requests
        #expect(firstRequests.filter { $0.endpoint == "getPlaylist" }.count == 1)

        let repeated = try await library.playlistEntryPages(
            id: "playlist-1", from: 0, through: 4, total: 4, limit: 2, concurrency: 3
        )

        #expect(repeated.flatMap(\.entries).map(\.id) == entries.map(\.id))
        let requests = await transport.requests
        #expect(requests.filter { $0.endpoint == "getPlaylist" }.count == 2)
    }

    @Test func removingRepeatedPlaylistEntriesSendsTheirIndexesAndPreservesOtherCopies() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))
        let before = try await library.playlist(id: "playlist-1")
        let removedEntries = before.entries.dropFirst(2).map(\.id)
        #expect(removedEntries.count == 2)

        try await library.remove(entryIds: removedEntries, fromPlaylist: "playlist-1")

        let after = try await library.playlist(id: "playlist-1")
        #expect(after.entries.map(\.song.id) == ["repeat", "middle"])
        let requests = await transport.requests
        let edits = requests.filter { $0.endpoint == "updatePlaylist" }
        #expect(edits.count == 1)
        #expect(edits.first?.query["playlistId"] == ["playlist-1"])
        #expect(Set(edits.first?.query["songIndexToRemove"] ?? []) == ["2", "3"])
        #expect(edits.first?.query["songIdToAdd"] == nil)
        #expect(!requests.contains { $0.endpoint == "createPlaylist" || $0.endpoint == "deletePlaylist" })
    }

    @Test func stalePlaylistEntriesRejectMovesAndRemovalsWithoutWriting() async throws {
        let transport = SubsonicFixtureTransport()
        let library = SubsonicLibrary(connection: connection(transport: transport))
        let before = try await library.playlist(id: "playlist-1")
        let staleEntry = try #require(before.entries.dropFirst(2).first)
        await transport.replacePlaylistSongs(with: ["tail", "repeat", "middle", "repeat"])

        try await expectLibraryError(.stalePlaylistEntry) {
            try await library.move(entryId: staleEntry.id, inPlaylist: "playlist-1", to: 0)
        }
        try await expectLibraryError(.stalePlaylistEntry) {
            try await library.remove(entryIds: [staleEntry.id], fromPlaylist: "playlist-1")
        }

        let requests = await transport.requests
        #expect(!requests.contains { ["createPlaylist", "updatePlaylist", "deletePlaylist"].contains($0.endpoint) })
        let after = try await library.playlist(id: "playlist-1")
        #expect(after.entries.map(\.song.id) == ["tail", "repeat", "middle", "repeat"])
    }

    @Test func playlistsOwnedByAnotherListenerRejectEveryWrite() async throws {
        let transport = SubsonicFixtureTransport(playlistOwner: "another-listener")
        let library = SubsonicLibrary(connection: connection(transport: transport))
        let playlists: any MusicLibraryPlaylists = library
        let playlist = try await library.playlist(id: "playlist-1")
        let entry = try #require(playlist.entries.first)
        #expect(!playlist.canEdit)

        try await expectLibraryError(.playlistNotEditable) {
            try await library.add(["song-1"], toPlaylist: "playlist-1")
        }
        try await expectLibraryError(.playlistNotEditable) {
            try await library.remove(entryIds: [entry.id], fromPlaylist: "playlist-1")
        }
        try await expectLibraryError(.playlistNotEditable) {
            try await library.move(entryId: entry.id, inPlaylist: "playlist-1", to: 1)
        }
        try await expectLibraryError(.playlistNotEditable) {
            try await library.updatePlaylist(id: "playlist-1", name: "Changed", comment: "Changed", isPublic: true)
        }
        try await expectLibraryError(.playlistNotEditable) {
            try await playlists.renamePlaylist(id: "playlist-1", name: "Changed")
        }
        try await expectLibraryError(.playlistNotEditable) {
            try await playlists.deletePlaylist(id: "playlist-1")
        }

        let requests = await transport.requests
        #expect(!requests.contains { ["createPlaylist", "updatePlaylist", "deletePlaylist"].contains($0.endpoint) })
    }

    /// A smart playlist is the listener's own, but its server marks it read-only and refuses changes to its songs.
    @Test func readOnlyPlaylistsRejectEveryWriteEvenWhenTheListenersOwn() async throws {
        let transport = SubsonicFixtureTransport(playlistReadOnly: true)
        let library = SubsonicLibrary(connection: connection(transport: transport))
        let playlist = try await library.playlist(id: "playlist-1")
        #expect(!playlist.canEdit)
        try await expectLibraryError(.playlistNotEditable) {
            try await library.add(["song-1"], toPlaylist: "playlist-1")
        }
        let requests = await transport.requests
        #expect(!requests.contains { $0.endpoint == "updatePlaylist" })
    }

    @Test func playlistProtocolRenamesAndDeletesOwnedPlaylists() async throws {
        let transport = SubsonicFixtureTransport()
        let connection = connection(transport: transport)
        let playlists: any MusicLibraryPlaylists = SubsonicLibrary(connection: connection)
        let before = try await playlists.playlist(id: "playlist-1")
        let revision = connection.state.revision

        try await playlists.renamePlaylist(id: "playlist-1", name: "Evening drive")
        let renamed = try await playlists.playlist(id: "playlist-1")
        try await playlists.deletePlaylist(id: "playlist-1")

        #expect(renamed.summary.name == "Evening drive")
        #expect(renamed.entries.map(\.id) == before.entries.map(\.id))
        #expect(renamed.entries.map(\.song.id) == before.entries.map(\.song.id))
        // No list of songs, albums or artists changes with a playlist, so none is read again.
        #expect(connection.state.revision == revision)
        let requests = await transport.requests
        let edits = requests.filter { ["updatePlaylist", "deletePlaylist"].contains($0.endpoint) }
        #expect(edits.map(\.endpoint) == ["updatePlaylist", "deletePlaylist"])
        let rename = try #require(edits.first)
        #expect(rename.query["playlistId"] == ["playlist-1"])
        #expect(rename.query["name"] == ["Evening drive"])
        #expect(rename.query["comment"] == nil)
        #expect(rename.query["public"] == nil)
        #expect(rename.query["songIdToAdd"] == nil)
        #expect(rename.query["songIndexToRemove"] == nil)
        let delete = try #require(edits.last)
        #expect(delete.query["id"] == ["playlist-1"])
        #expect(requests.filter { $0.endpoint == "getPlaylist" }.count == 4)
        #expect(!requests.contains { $0.endpoint == "createPlaylist" })
    }

    @Test func structuredLyricsConvertMillisecondsAndSubtractPositiveOffset() async throws {
        let transport = SubsonicFixtureTransport()
        let connection = connection(transport: transport)
        _ = try await connection.loadCapabilities()

        let result = try await connection.musicLibrary.lyrics(itemId: "song-1", allstarrRich: true)

        let lyrics = try #require(result)
        #expect(lyrics.timing == .line)
        #expect(lyrics.lines.map(\.text) == ["First line", "Second line", "Last line"])
        #expect(lyrics.lines.map(\.start) == [1, 3.25, 5])
        #expect(Array(lyrics.lines.map(\.end).prefix(2)) == [3.25, 5])
        #expect(lyrics.lines.allSatisfy { $0.words.isEmpty })
        let requests = await transport.requests
        let request = try #require(requests.first { $0.endpoint == "getLyricsBySongId" })
        #expect(request.query["id"] == ["song-1"])
        #expect(!requests.contains { $0.endpoint == "getLyrics" })
    }

    @Test func legacyLyricsFallBackToArtistAndTitleWithoutInventingTiming() async throws {
        let transport = SubsonicFixtureTransport(responses: ["ping": SubsonicFixtureJSON.legacyPing])
        let connection = connection(transport: transport)
        let capabilities = try await connection.loadCapabilities()
        #expect(!capabilities.lyrics)

        let result = try await connection.musicLibrary.lyrics(itemId: "song-1", allstarrRich: false)

        let lyrics = try #require(result)
        #expect(lyrics.timing == .plain)
        #expect(lyrics.lines.map(\.text) == ["First plain line", "Second plain line"])
        #expect(lyrics.lines.allSatisfy { $0.start == nil && $0.end == nil })
        let requests = await transport.requests
        let request = try #require(requests.first { $0.endpoint == "getLyrics" })
        #expect(request.query["artist"] == ["Juno Reyes"])
        #expect(request.query["title"] == ["Northbound"])
        #expect(!requests.contains { $0.endpoint == "getLyricsBySongId" })
    }

    @Test func streamURLsUseVerifiedTokensAndFreshSaltsWithoutPasswords() async throws {
        let transport = SubsonicFixtureTransport()
        let connection = connection(transport: transport)
        let resolver = SubsonicStreamResolver(connection: connection, networkKind: { .wifi })
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac")

        let first = try await resolver.source(for: track)
        let second = try await resolver.source(for: track, startOffset: 42.5)

        guard case .file(let firstURL, let headers, let container) = first,
            case .file(let secondURL, _, _) = second
        else {
            Issue.record("Original quality should resolve to a file stream")
            return
        }
        #expect(headers.isEmpty)
        #expect(container == "flac")
        #expect(firstURL.path == "/music/rest/stream.view")
        var salts: [String] = []
        for url in [firstURL, secondURL] {
            let values = query(url)
            let salt = try #require(values["s"]?.first)
            let token = try #require(values["t"]?.first)
            let expected = Insecure.MD5.hash(data: Data(("fixture-password" + salt).utf8))
                .map { String(format: "%02x", $0) }.joined()
            #expect(!salt.isEmpty)
            #expect(token == expected)
            #expect(values["id"] == ["song-1"])
            #expect(values["u"] == ["listener"])
            #expect(values["c"] == ["Songbird"])
            #expect(values["p"] == nil)
            #expect(values["password"] == nil)
            #expect(values["apiKey"] == nil)
            #expect(values["offset"] == nil)
            #expect(values["timeOffset"] == nil)
            #expect(!url.absoluteString.contains("fixture-password"))
            salts.append(salt)
        }
        #expect(Set(salts).count == 2)
    }

    @Test func cellularQualityMapsBitsPerSecondToSubsonicKilobits() async throws {
        let resolver = SubsonicStreamResolver(
            connection: connection(transport: SubsonicFixtureTransport()),
            settings: StreamingQualitySettings(onCellular: .normal), networkKind: { .cellular }
        )
        let track = PlayableTrack(
            id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac", bitrate: 921_000
        )

        let source = try await resolver.source(for: track)

        guard case .transcode(let url, _, let container) = source else {
            Issue.record("Cellular normal quality should resolve to a transcode")
            return
        }
        #expect(container == "mp3")
        #expect(query(url)["format"] == ["mp3"])
        #expect(query(url)["maxBitRate"] == ["192"])
        #expect(query(url)["offset"] == nil)
        #expect(query(url)["timeOffset"] == nil)
    }

    @Test func legacyTranscodesResumeWithWholeSecondTimeOffset() async throws {
        let transport = SubsonicFixtureTransport(responses: ["ping": SubsonicFixtureJSON.legacyPing])
        let resolver: any MusicStreamResolving = connection(transport: transport).musicStreamResolver(
            settings: StreamingQualitySettings(onCellular: .normal), networkKind: { .cellular }
        )
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac")

        let source = try await resolver.source(for: track, startOffset: 37.75)

        guard case .transcode(let url, _, _) = source else {
            Issue.record("Expected a resumed legacy transcode")
            return
        }
        #expect(url.path(percentEncoded: false) == "/music/rest/stream.view")
        #expect(query(url)["timeOffset"] == ["37"])
        #expect(query(url)["offset"] == nil)
        #expect(query(url)["format"] == ["mp3"])
    }

    @Test func transcodeOffsetExtensionPreservesFractionalResumeSeconds() async throws {
        let extensions =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"transcodeOffset","versions":[1]}]}}"#
        let transport = SubsonicFixtureTransport(responses: ["getOpenSubsonicExtensions": extensions])
        let resolver: any MusicStreamResolving = connection(transport: transport).musicStreamResolver(
            settings: StreamingQualitySettings(onCellular: .normal), networkKind: { .cellular }
        )
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac")

        let source = try await resolver.source(for: track, startOffset: 37.75)

        guard case .transcode(let url, _, _) = source else {
            Issue.record("Expected a resumed OpenSubsonic transcode")
            return
        }
        #expect(url.path(percentEncoded: false) == "/music/rest/stream.view")
        #expect(query(url)["offset"] == ["37.75"])
        #expect(query(url)["timeOffset"] == nil)
    }

    @Test func negotiatedTranscodesResumeAtTheRequestedOffset() async throws {
        let extensions =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"transcoding","versions":[1]}]}}"#
        let transport = SubsonicFixtureTransport(responses: ["getOpenSubsonicExtensions": extensions])
        let resolver: any MusicStreamResolving = connection(transport: transport).musicStreamResolver(
            settings: StreamingQualitySettings(onCellular: .normal), networkKind: { .cellular }
        )
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac")

        let source = try await resolver.source(for: track, startOffset: 41.625)

        guard case .transcode(let url, _, _) = source else {
            Issue.record("Expected a resumed negotiated transcode")
            return
        }
        #expect(url.path(percentEncoded: false) == "/music/rest/getTranscodeStream.view")
        #expect(query(url)["offset"] == ["41.625"])
        #expect(query(url)["transcodeParams"] == ["codec=mp3&rate=192000&tag=A+B/C"])
        #expect(query(url)["timeOffset"] == nil)
    }

    @Test func invalidResumeOffsetsFailBeforeCapabilityRequests() async throws {
        let transport = SubsonicFixtureTransport()
        let resolver: any MusicStreamResolving = connection(transport: transport).musicStreamResolver(networkKind: {
            .wifi
        })
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac")

        for offset in [-0.25, Double.nan, Double.infinity, -Double.infinity] {
            do {
                _ = try await resolver.source(for: track, startOffset: offset)
                Issue.record("Expected invalid resume offsets to fail")
            } catch let error as URLError {
                #expect(error.code == .badURL)
            }
        }

        let requests = await transport.requests
        #expect(requests.isEmpty)
    }

    @Test func transcodingExtensionPostsBitrateProfileAndPreservesSignedParameters() async throws {
        let extensions =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"transcoding","versions":[1]}]}}"#
        let transport = SubsonicFixtureTransport(responses: ["getOpenSubsonicExtensions": extensions])
        let resolver = SubsonicStreamResolver(
            connection: connection(transport: transport), settings: StreamingQualitySettings(onCellular: .normal),
            networkKind: { .cellular }
        )
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac")

        let source = try await resolver.source(for: track)

        guard case .transcode(let url, let headers, let container) = source else {
            Issue.record("The negotiated MP3 stream should resolve to a transcode")
            return
        }
        #expect(container == "mp3")
        #expect(headers.isEmpty)
        #expect(url.path == "/music/rest/getTranscodeStream.view")
        let values = query(url)
        #expect(values["mediaId"] == ["song-1"])
        #expect(values["mediaType"] == ["song"])
        #expect(values["offset"] == ["0"])
        #expect(values["transcodeParams"] == ["codec=mp3&rate=192000&tag=A+B/C"])
        #expect(values["u"] == ["listener"])
        #expect(values["t"]?.first?.count == 32)
        #expect(values["s"]?.first?.isEmpty == false)
        #expect(values["p"] == nil)
        let encodedQuery = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
        #expect(encodedQuery.contains("%2B"))
        #expect(!encodedQuery.contains("%253D"))
        #expect(!encodedQuery.contains("%252B"))
        let requests = await transport.requests
        let decision = try #require(requests.first { $0.endpoint == "getTranscodeDecision" })
        #expect(decision.method == "POST")
        #expect(decision.contentType == "application/json")
        #expect(decision.query["mediaId"] == ["song-1"])
        #expect(decision.query["mediaType"] == ["song"])
        let body = try #require(decision.body)
        let profile = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((profile["maxAudioBitrate"] as? Int) == 192_000)
        #expect((profile["maxTranscodingAudioBitrate"] as? Int) == 192_000)
        let profiles = try #require(profile["transcodingProfiles"] as? [[String: Any]])
        let output = try #require(profiles.first)
        #expect((output["container"] as? String) == "mp3")
        #expect((output["audioCodec"] as? String) == "mp3")
        #expect((output["protocol"] as? String) == "http")
    }

    @Test func advertisedAPIKeysSignStreamsWithoutPasswordAuthenticationParameters() async throws {
        let extensions =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"apiKeyAuthentication","versions":[1]}]}}"#
        let transport = SubsonicFixtureTransport(responses: ["getOpenSubsonicExtensions": extensions])
        let connection = SubsonicConnection(
            baseURL: URL(string: "https://music.example/music")!, username: "listener",
            credentials: .apiKey("fixture-api-key"), transport: transport
        )
        let resolver = SubsonicStreamResolver(connection: connection, networkKind: { .wifi })
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac")

        let source = try await resolver.source(for: track)

        guard case .file(let url, _, _) = source else {
            Issue.record("Original quality should resolve to a file stream")
            return
        }
        let values = query(url)
        #expect(values["apiKey"] == ["fixture-api-key"])
        #expect(values["id"] == ["song-1"])
        for key in ["u", "t", "s", "p"] { #expect(values[key] == nil) }
        #expect(connection.serverCapabilities?.supports(.apiKeyAuthentication) == true)
    }

    @Test func unadvertisedAPIKeysAreRejectedByDiscoveryAndStreamResolution() async throws {
        let transport = SubsonicFixtureTransport()
        let connection = SubsonicConnection(
            baseURL: URL(string: "https://music.example/music")!, username: "listener",
            credentials: .apiKey("fixture-api-key"), transport: transport
        )
        let resolver = SubsonicStreamResolver(connection: connection, networkKind: { .wifi })
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", container: "flac")

        try await expectLibraryError(.apiKeyAuthenticationUnavailable) {
            _ = try await connection.loadCapabilities()
        }
        try await expectLibraryError(.apiKeyAuthenticationUnavailable) {
            _ = try await resolver.source(for: track)
        }

        let requests = await transport.requests
        #expect(requests.filter { $0.endpoint == "getOpenSubsonicExtensions" }.count == 1)
        #expect(!requests.contains { $0.endpoint == "getTranscodeDecision" })
    }

    @Test func capabilitiesAreCachedAndDuplicateExtensionsAreMerged() async throws {
        let extensions =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"songLyrics","versions":[1]},{"name":"songLyrics","versions":[1,2]},{"name":"transcodeOffset","versions":[1]}]}}"#
        let transport = SubsonicFixtureTransport(responses: ["getOpenSubsonicExtensions": extensions])
        let connection = connection(transport: transport)

        let capabilities = try await connection.loadCapabilities()
        let cached = try await connection.loadCapabilities()

        #expect(capabilities == cached)
        #expect(connection.capabilities == capabilities)
        #expect(capabilities.lyrics)
        #expect(capabilities.similarTracks)
        #expect(capabilities.jumpBackIn)
        #expect(capabilities.albumLists)
        #expect(capabilities.homeAlbums)
        #expect(capabilities.playlistEditing)
        #expect(capabilities.musicFolders)
        #expect(!capabilities.recentPlays)
        #expect(!capabilities.mixes)
        #expect(!capabilities.similarAlbums)
        #expect(!capabilities.playlistPins)
        let server = try #require(connection.serverCapabilities)
        #expect(server.serverType == "navidrome")
        #expect(server.serverVersion == "0.54.4")
        #expect(server.apiVersion == "1.16.1")
        #expect(server.isOpenSubsonic)
        #expect(Set(server.extensions["songLyrics"] ?? []) == [1, 2])
        #expect(server.extensions["songLyrics"]?.count == 2)
        let requests = await transport.requests
        #expect(requests.filter { $0.endpoint == "ping" }.count == 1)
        #expect(requests.filter { $0.endpoint == "getOpenSubsonicExtensions" }.count == 1)
    }

    @Test func legacyCapabilitiesSkipExtensionsAndVersionGateOptionalFeatures() async throws {
        let transport = SubsonicFixtureTransport(responses: ["ping": SubsonicFixtureJSON.oldPing])
        let connection = connection(transport: transport)

        let capabilities = try await connection.loadCapabilities()

        #expect(!capabilities.lyrics)
        #expect(!capabilities.similarTracks)
        #expect(!capabilities.jumpBackIn)
        #expect(!capabilities.albumLists)
        #expect(!capabilities.homeAlbums)
        let server = try #require(connection.serverCapabilities)
        #expect(!server.isOpenSubsonic)
        #expect(server.extensions.isEmpty)
        let requests = await transport.requests
        #expect(!requests.contains { $0.endpoint == "getOpenSubsonicExtensions" })
    }

    @Test func concurrentCapabilityLoadsShareOneDiscovery() async throws {
        let transport = SubsonicFixtureTransport()
        let connection = connection(transport: transport)

        async let first = connection.loadCapabilities()
        async let second = connection.loadCapabilities()
        async let third = connection.loadCapabilities()
        let snapshots = try await (first, second, third)

        #expect(snapshots.0 == snapshots.1)
        #expect(snapshots.1 == snapshots.2)
        #expect(snapshots.0.lyrics)
        let requests = await transport.requests
        #expect(requests.filter { $0.endpoint == "ping" }.count == 1)
        #expect(requests.filter { $0.endpoint == "getOpenSubsonicExtensions" }.count == 1)
    }

    @Test func openSubsonicWithoutSongLyricsDoesNotAdvertiseLyrics() async throws {
        let extensions =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"transcodeOffset","versions":[1]}]}}"#
        let transport = SubsonicFixtureTransport(responses: ["getOpenSubsonicExtensions": extensions])
        let connection = connection(transport: transport)

        let capabilities = try await connection.loadCapabilities()

        #expect(connection.serverCapabilities?.isOpenSubsonic == true)
        #expect(!capabilities.lyrics)
    }

    /// A song counts once half of it or four minutes has gone by; a skip after a few seconds is announced as
    /// playing and never submitted as a play.
    @Test func aSkippedSongIsNotSubmittedAsAPlay() async throws {
        let transport = SubsonicFixtureTransport()
        let reporter = SubsonicPlaybackReporter(connection: connection(transport: transport))
        let song = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", duration: 205)
        let long = PlayableTrack(id: "song-2", title: "Long", artist: "Juno Reyes", duration: 900)
        let unknown = PlayableTrack(id: "song-3", title: "Unknown length", artist: "Juno Reyes")

        for (session, track, stop) in [
            ("skipped", song, 4.0), ("half", song, 102.5), ("long-short", long, 200.0), ("long-four", long, 240.0),
            ("unknown-short", unknown, 200.0), ("unknown-four", unknown, 241.0),
        ] {
            await reporter.started(
                track: track, playSessionId: session, positionSeconds: 0, isPaused: false, method: .directPlay)
            await reporter.stopped(track: track, playSessionId: session, positionSeconds: stop)
        }
        await reporter.heardEarlier(track: song, playSessionId: "offline-skip", positionSeconds: 12, startedAt: .now)
        await reporter.heardEarlier(track: song, playSessionId: "offline-whole", positionSeconds: 205, startedAt: .now)
        await reporter.waitForPendingReports()

        let scrobbles = await transport.requests.filter { $0.endpoint == "scrobble" }
        #expect(scrobbles.filter { $0.query["submission"] == ["false"] }.count == 6)
        let submitted = scrobbles.filter { $0.query["submission"] == ["true"] }.map { $0.query["id"]?.first }
        #expect(submitted == ["song-1", "song-2", "song-3", "song-1"])
        #expect(
            SubsonicPlaybackReporter.counts(102.4, of: 205) == false
                && SubsonicPlaybackReporter.counts(.nan, of: 205) == false)
    }

    /// A play is submitted once enough of it has gone by, not at its stop: what comes after can't take it back, and
    /// iOS may close a paused app before there is a stop.
    @Test func aSongHeardPastHalfCountsOnceWhateverFollows() async throws {
        let transport = SubsonicFixtureTransport()
        let reporter = SubsonicPlaybackReporter(connection: connection(transport: transport))
        let song = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", duration: 205)
        func submissions() async -> Int {
            await reporter.waitForPendingReports()
            return await transport.requests.count {
                $0.endpoint == "scrobble" && $0.query["submission"] == ["true"]
            }
        }
        func progress(_ session: String, _ positions: [TimeInterval]) async {
            for position in positions {
                await reporter.progress(
                    track: song, playSessionId: session, positionSeconds: position, isPaused: false,
                    method: .directPlay)
            }
        }
        for session in ["again", "peeked"] {
            await reporter.started(
                track: song, playSessionId: session, positionSeconds: 0, isPaused: false, method: .directPlay)
        }

        await progress("again", Array(stride(from: 10, through: 100, by: 10)))
        #expect(await submissions() == 0)
        await progress("again", [110, 120, 200])
        #expect(await submissions() == 1)
        // Started over and left after five seconds: that much was heard all the same, and it stays one play.
        await progress("again", [2])
        await reporter.stopped(track: song, playSessionId: "again", positionSeconds: 5)
        #expect(await submissions() == 1)
        // A look at the end and back again isn't a listen.
        await progress("peeked", [10, 190, 12])
        await reporter.stopped(track: song, playSessionId: "peeked", positionSeconds: 15)
        #expect(await submissions() == 1)
        // Closed at 2:30 and taken up again there: it counted before, and the last minute isn't another play. Taken up
        // near its beginning, what follows is one.
        for (session, start) in [("last-minute", 150.0), ("most-of-it", 40)] {
            await reporter.started(
                track: song, playSessionId: session, positionSeconds: start, isPaused: false, method: .directPlay)
            await progress(session, Array(stride(from: start + 10, through: 200, by: 10)))
            await reporter.stopped(track: song, playSessionId: session, positionSeconds: 205)
        }
        #expect(await submissions() == 2)
    }

    @Test func legacyPlaybackScrobblesOnceAtStartAndEndOfEachSession() async throws {
        let transport = SubsonicFixtureTransport()
        let reporter = SubsonicPlaybackReporter(connection: connection(transport: transport))
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", duration: 205)

        await reporter.started(
            track: track, playSessionId: "play-1", positionSeconds: 0, isPaused: false, method: .directPlay)
        await reporter.started(
            track: track, playSessionId: "play-1", positionSeconds: 0, isPaused: false, method: .directPlay)
        await reporter.progress(
            track: track, playSessionId: "play-1", positionSeconds: 100, isPaused: true, method: .directPlay)
        await reporter.stopped(track: track, playSessionId: "play-1", positionSeconds: 205)
        await reporter.stopped(track: track, playSessionId: "play-1", positionSeconds: 205)
        await reporter.started(
            track: track, playSessionId: "play-1", positionSeconds: 0, isPaused: false, method: .directPlay)
        await reporter.waitForPendingReports()

        let requests = await transport.requests
        let scrobbles = requests.filter { $0.endpoint == "scrobble" }
        #expect(scrobbles.count == 2)
        #expect(scrobbles.map { $0.query["submission"] } == [["false"], ["true"]])
        #expect(scrobbles.allSatisfy { $0.query["id"] == ["song-1"] })
        let completed = try #require(scrobbles.last)
        let timestamp = try #require(completed.query["time"]?.first)
        #expect(Int64(timestamp) != nil)
        #expect(!requests.contains { $0.endpoint == "reportPlayback" })
    }

    @Test func richPlaybackReportsKeepEventOrderAndIgnoreSeparateScrobbles() async throws {
        let extensions =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"playbackReport","versions":[1]}]}}"#
        let transport = SubsonicFixtureTransport(responses: ["getOpenSubsonicExtensions": extensions])
        let reporter = SubsonicPlaybackReporter(connection: connection(transport: transport))
        // Seven seconds long, so the stop at 3.75 s is past its half and counts as a play.
        let track = PlayableTrack(id: "song-1", title: "Northbound", artist: "Juno Reyes", duration: 7)

        await reporter.started(
            track: track, playSessionId: "play-1", positionSeconds: 0.125, isPaused: false, method: .transcode)
        await reporter.started(
            track: track, playSessionId: "play-1", positionSeconds: 0.125, isPaused: false, method: .transcode)
        await reporter.progress(
            track: track, playSessionId: "play-1", positionSeconds: 1.25, isPaused: false, method: .transcode)
        await reporter.progress(
            track: track, playSessionId: "play-1", positionSeconds: 2.5, isPaused: true, method: .transcode)
        await reporter.stopped(track: track, playSessionId: "play-1", positionSeconds: 3.75)
        await reporter.stopped(track: track, playSessionId: "play-1", positionSeconds: 3.75)
        await reporter.progress(
            track: track, playSessionId: "play-1", positionSeconds: 4, isPaused: false, method: .transcode)
        await reporter.waitForPendingReports()

        let requests = await transport.requests
        let events = requests.filter { $0.endpoint == "scrobble" || $0.endpoint == "reportPlayback" }
        #expect(
            events.map(\.endpoint) == [
                "scrobble", "reportPlayback", "reportPlayback", "reportPlayback", "reportPlayback", "scrobble",
            ])
        let reports = events.filter { $0.endpoint == "reportPlayback" }
        #expect(reports.map { $0.query["state"] } == [["playing"], ["playing"], ["paused"], ["stopped"]])
        #expect(reports.map { $0.query["positionMs"] } == [["125"], ["1250"], ["2500"], ["3750"]])
        #expect(reports.allSatisfy { $0.query["mediaId"] == ["song-1"] && $0.query["mediaType"] == ["song"] })
        #expect(reports.allSatisfy { $0.query["ignoreScrobble"] == ["true"] })
        let scrobbles = events.filter { $0.endpoint == "scrobble" }
        #expect(scrobbles.map { $0.query["submission"] } == [["false"], ["true"]])
    }

    @Test func probeReadsPingMetadataWithoutSendingCredentials() async throws {
        let transport = SubsonicFixtureTransport()
        let probe = SubsonicServerProbe(transport: transport)
        let address = try #require(URL(string: "https://music.example/music"))

        let info = try await probe.details(at: address, timeout: 4, securityPolicy: .init())

        #expect(info.serverType == "navidrome")
        #expect(info.serverVersion == "0.54.4")
        #expect(info.apiVersion == "1.16.1")
        #expect(info.isOpenSubsonic)
        #expect(info.summary.address == address)
        #expect(!info.summary.name.isEmpty)
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.endpoint == "ping")
        #expect(request.url.path == "/music/rest/ping.view")
        #expect(request.timeout == 4)
        for key in ["u", "p", "t", "s", "apiKey"] {
            #expect(request.query[key] == nil)
        }
    }

    @Test func probeProtocolExposesProductProtocolAndMergedExtensionMetadata() async throws {
        let extensions =
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"songLyrics","versions":[1]},{"name":"songLyrics","versions":[2,1]},{"name":"transcodeOffset","versions":[1]}]}}"#
        let transport = SubsonicFixtureTransport(responses: ["getOpenSubsonicExtensions": extensions])
        let probe: any ServerProbing = SubsonicServerProbe(transport: transport)
        let address = try #require(
            URL(string: "https://music.example/music?u=ignored&p=ignored&t=ignored&s=ignored&apiKey=ignored"))

        let info = try await probe.probe(at: address, timeout: 4, securityPolicy: .init(), reuseVerified: false)

        #expect(info.kind == .subsonic)
        #expect(info.productName == "navidrome")
        #expect(info.productVersion == "0.54.4")
        #expect(info.apiVersion == "1.16.1")
        #expect(info.isOpenSubsonic)
        #expect(info.extensions == ["songLyrics": [1, 2], "transcodeOffset": [1]])
        #expect(info.summary.address == address)
        #expect(info.summary.name == "navidrome")
        #expect(info.summary.version == "0.54.4")
        let requests = await transport.requests
        #expect(requests.map(\.endpoint) == ["ping", "getOpenSubsonicExtensions"])
        for request in requests {
            #expect(request.timeout == 4)
            #expect(request.url.path(percentEncoded: false).hasPrefix("/music/rest/"))
            for key in ["u", "p", "t", "s", "apiKey"] {
                #expect(request.query[key] == nil)
            }
        }
    }

    @Test func probeProtocolPreservesLegacyServerMetadataWithoutExtensions() async throws {
        let transport = SubsonicFixtureTransport(responses: ["ping": SubsonicFixtureJSON.oldPing])
        let probe: any ServerProbing = SubsonicServerProbe(transport: transport)
        let address = try #require(URL(string: "https://music.example/music"))

        let info = try await probe.probe(at: address)

        #expect(info.kind == .subsonic)
        #expect(info.productName == nil)
        #expect(info.productVersion == nil)
        #expect(info.apiVersion == "1.7.0")
        #expect(!info.isOpenSubsonic)
        #expect(info.extensions.isEmpty)
        #expect(info.summary.name == "Subsonic")
        #expect(info.summary.version == "1.7.0")
        let requests = await transport.requests
        #expect(requests.map(\.endpoint) == ["ping"])
    }

    @Test func probeProtocolRecognizesAuthenticationRequiredPingAndExtensions() async throws {
        let ping =
            #"{"subsonic-response":{"status":"failed","version":"1.16.1","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true,"error":{"code":40,"message":"Authentication required"}}}"#
        let extensions =
            #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":40,"message":"Authentication required"}}}"#
        let transport = SubsonicFixtureTransport(
            responses: ["ping": ping, "getOpenSubsonicExtensions": extensions], statusCodes: ["ping": 401]
        )
        let probe: any ServerProbing = SubsonicServerProbe(transport: transport)
        let address = try #require(URL(string: "https://music.example/music"))

        let info = try await probe.probe(at: address)

        #expect(info.kind == .subsonic)
        #expect(info.productName == "navidrome")
        #expect(info.productVersion == "0.54.4")
        #expect(info.apiVersion == "1.16.1")
        #expect(info.isOpenSubsonic)
        #expect(info.extensions.isEmpty)
        let requests = await transport.requests
        #expect(requests.map(\.endpoint) == ["ping", "getOpenSubsonicExtensions"])
        for request in requests {
            for key in ["u", "p", "t", "s", "apiKey"] {
                #expect(request.query[key] == nil)
            }
        }
    }

    @Test(arguments: [401, 403, 404, 501])
    func probeProtocolTreatsUnavailableExtensionsAsBestEffort(statusCode: Int) async throws {
        let transport = SubsonicFixtureTransport(statusCodes: ["getOpenSubsonicExtensions": statusCode])
        let probe: any ServerProbing = SubsonicServerProbe(transport: transport)
        let address = try #require(URL(string: "https://music.example/music"))

        let info = try await probe.probe(at: address)

        #expect(info.kind == .subsonic)
        #expect(info.apiVersion == "1.16.1")
        #expect(info.isOpenSubsonic)
        #expect(info.extensions.isEmpty)
    }

    @Test func unauthenticatedProbeRecognizesAnAuthenticationRequiredPing() async throws {
        let ping =
            #"{"subsonic-response":{"status":"failed","version":"1.16.1","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true,"error":{"code":40,"message":"Authentication required"}}}"#
        let transport = SubsonicFixtureTransport(responses: ["ping": ping])
        let address = try #require(URL(string: "https://music.example/music"))
        let trailingSlash = try #require(URL(string: "https://music.example/music/"))
        let probe = SubsonicServerProbe(transport: transport)

        let details = try await probe.details(at: address)
        let summary = try await probe.summary(at: trailingSlash)

        #expect(details.isOpenSubsonic)
        #expect(details.summary.id == summary.id)
        #expect(details.summary.name == "navidrome")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SONGBIRD_SUBSONIC_DEMO"] == "1"))
    func navidromeDemoBrowsesSearchesStreamsAndRequestsLyrics() async throws {
        let address = try #require(URL(string: "https://demo.navidrome.org"))
        let connection = SubsonicConnection(baseURL: address, username: "demo", credentials: .password("demo"))
        _ = try await connection.loadCapabilities()
        let library = connection.musicLibrary
        // The app's check that a Subsonic server is there; a folder id it couldn't read took every page offline.
        #expect(try await !library.musicLibraries().isEmpty)
        let page = try await library.albums(startIndex: 0, limit: 5)
        let summary = try #require(page.albums.first)
        let album = try await library.album(id: summary.id, includesMoreFromArtist: false)
        let song = try #require(album.tracks.first)
        let search = try await library.search(song.track.title, limit: 10)
        #expect(!search.merged.isEmpty)
        let resolver = SubsonicStreamResolver(connection: connection, networkKind: { .wifi })
        let source = try await resolver.source(for: song.track)
        let url: URL
        let headers: [String: String]
        switch source {
        case .file(let streamURL, let streamHeaders, _), .transcode(let streamURL, let streamHeaders, _):
            url = streamURL
            headers = streamHeaders
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.allHTTPHeaderFields = headers
        request.setValue("bytes=0-31", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        defer { bytes.task.cancel() }
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200 || http.statusCode == 206)
        var received = 0
        for try await _ in bytes {
            received += 1
            if received == 32 { break }
        }
        #expect(received > 0)
        let lyrics = try await library.lyrics(itemId: song.id, allstarrRich: false)
        if let lyrics { #expect(!lyrics.lines.isEmpty) }

        // A seek far into a converted stream: the server is asked to start there and answers with audio.
        let converting = SubsonicStreamResolver(
            connection: connection, settings: .init(onWiFi: .low, onCellular: .low), networkKind: { .wifi }
        )
        guard
            case .transcode(let seekURL, let seekHeaders, let container) = try await converting.source(
                for: song.track, startOffset: 60
            )
        else {
            Issue.record("Expected a converted stream at the low quality setting")
            return
        }
        #expect(!container.isEmpty)
        var seek = URLRequest(url: seekURL)
        seek.timeoutInterval = 30
        seek.allHTTPHeaderFields = seekHeaders
        let (seekBytes, seekResponse) = try await URLSession.shared.bytes(for: seek)
        defer { seekBytes.task.cancel() }
        #expect((seekResponse as? HTTPURLResponse)?.statusCode == 200)
        var seekReceived = 0
        for try await _ in seekBytes {
            seekReceived += 1
            if seekReceived == 4_096 { break }
        }
        #expect(seekReceived == 4_096)
    }

    private func connection(transport: any HTTPTransport) -> SubsonicConnection {
        SubsonicConnection(
            baseURL: URL(string: "https://music.example/music")!, username: "listener",
            credentials: .password("fixture-password"), transport: transport
        )
    }

    private func query(_ url: URL?) -> [String: [String]] {
        guard let url else { return [:] }
        return SubsonicRecordedRequest.query(url: url)
    }

    private func expectLibraryError(
        _ expected: SubsonicLibraryError, operation: () async throws -> Void
    ) async throws {
        do {
            try await operation()
            Issue.record("Expected the operation to fail with \(expected)")
        } catch let error as SubsonicLibraryError {
            #expect(error == expected)
        }
    }
}

private struct SubsonicRecordedRequest: Sendable {
    let endpoint: String
    let url: URL
    let query: [String: [String]]
    let timeout: TimeInterval
    let method: String
    let contentType: String?
    let body: Data?

    static func query(url: URL) -> [String: [String]] {
        var values: [String: [String]] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            values[item.name, default: []].append(item.value ?? "")
        }
        return values
    }
}

private actor SubsonicFixtureTransport: HTTPTransport {
    private(set) var requests: [SubsonicRecordedRequest] = []
    private let responses: [String: String]
    private let playlistOwner: String
    private let playlistReadOnly: Bool
    private let statusCodes: [String: Int]
    private var playlistSongIDs = ["repeat", "middle", "repeat", "tail"]
    private var playlistName = "Road trip"

    init(
        responses: [String: String] = [:], playlistOwner: String = "listener", playlistReadOnly: Bool = false,
        statusCodes: [String: Int] = [:]
    ) {
        self.responses = responses
        self.playlistOwner = playlistOwner
        self.playlistReadOnly = playlistReadOnly
        self.statusCodes = statusCodes
    }

    func replacePlaylistSongs(with ids: [String]) {
        playlistSongIDs = ids
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let endpoint = url.lastPathComponent.replacingOccurrences(of: ".view", with: "")
        let recorded = SubsonicRecordedRequest(
            endpoint: endpoint, url: url, query: SubsonicRecordedRequest.query(url: url),
            timeout: request.timeoutInterval,
            method: request.httpMethod ?? "GET", contentType: request.value(forHTTPHeaderField: "Content-Type"),
            body: request.httpBody
        )
        requests.append(recorded)
        let json: String
        if let response = responses[endpoint] {
            json = response
        } else {
            switch endpoint {
            case "ping": json = SubsonicFixtureJSON.ping
            case "getOpenSubsonicExtensions": json = SubsonicFixtureJSON.extensions
            case "getArtists": json = SubsonicFixtureJSON.artists
            case "getArtist": json = SubsonicFixtureJSON.artist
            case "getAlbumList2": json = SubsonicFixtureJSON.albums
            case "getAlbum": json = SubsonicFixtureJSON.album
            case "getSong": json = SubsonicFixtureJSON.song
            case "search3": json = SubsonicFixtureJSON.search
            case "getStarred2": json = SubsonicFixtureJSON.starred
            case "getSimilarSongs2": json = SubsonicFixtureJSON.similarSongs
            case "getTranscodeDecision": json = SubsonicFixtureJSON.transcodeDecision
            case "getLyricsBySongId": json = SubsonicFixtureJSON.structuredLyrics
            case "getLyrics": json = SubsonicFixtureJSON.plainLyrics
            case "getPlaylist": json = try playlistJSON()
            case "createPlaylist":
                playlistSongIDs = recorded.query["songId"] ?? []
                playlistName = recorded.query["name"]?.first ?? playlistName
                json = try playlistJSON()
            case "updatePlaylist":
                playlistName = recorded.query["name"]?.first ?? playlistName
                let removed = Set((recorded.query["songIndexToRemove"] ?? []).compactMap(Int.init))
                playlistSongIDs = playlistSongIDs.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
                playlistSongIDs.append(contentsOf: recorded.query["songIdToAdd"] ?? [])
                json = SubsonicFixtureJSON.success
            case "star", "unstar", "deletePlaylist", "scrobble", "reportPlayback": json = SubsonicFixtureJSON.success
            default: throw URLError(.unsupportedURL)
            }
        }
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: statusCodes[endpoint] ?? 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )
        else { throw URLError(.badServerResponse) }
        return (Data(json.utf8), response)
    }

    private func playlistJSON() throws -> String {
        let entries = playlistSongIDs.map {
            ["id": $0, "title": $0, "artist": "Juno Reyes", "duration": 10] as [String: Any]
        }
        var playlist: [String: Any] = [
            "id": "playlist-1", "name": playlistName, "owner": playlistOwner, "public": false,
            "songCount": entries.count, "duration": entries.count * 10, "entry": entries,
        ]
        if playlistReadOnly { playlist["readonly"] = true }
        let response: [String: Any] = [
            "subsonic-response": ["status": "ok", "version": "1.16.1", "playlist": playlist]
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self)
    }
}

private actor SubsonicCatalogTransport: HTTPTransport {
    enum Catalog: Sendable {
        case paged
        case overlappingFolders
        case albumFallback
    }

    private(set) var requests: [SubsonicRecordedRequest] = []
    private let catalog: Catalog

    init(catalog: Catalog) { self.catalog = catalog }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let endpoint = url.lastPathComponent.replacingOccurrences(of: ".view", with: "")
        let recorded = SubsonicRecordedRequest(
            endpoint: endpoint, url: url, query: SubsonicRecordedRequest.query(url: url),
            timeout: request.timeoutInterval,
            method: request.httpMethod ?? "GET", contentType: request.value(forHTTPHeaderField: "Content-Type"),
            body: request.httpBody
        )
        requests.append(recorded)
        let data: Data
        switch endpoint {
        case "ping": data = Data(SubsonicFixtureJSON.ping.utf8)
        case "getOpenSubsonicExtensions": data = Data(SubsonicFixtureJSON.extensions.utf8)
        case "search3": data = try searchResponse(query: recorded.query)
        case "getAlbumList2":
            let albums: [[String: Any]] = [
                ["id": "album-a", "name": "First album", "songCount": 2, "duration": 20],
                ["id": "album-b", "name": "Second album", "songCount": 2, "duration": 20],
            ]
            data = try jsonResponse(payload: ["albumList2": ["album": albums]])
        case "getAlbum":
            guard let id = recorded.query["id"]?.first, ["album-a", "album-b"].contains(id) else {
                throw URLError(.badServerResponse)
            }
            let songs =
                id == "album-a"
                ? [["id": "charlie", "title": "Charlie"], ["id": "shared", "title": "Bravo"]]
                : [["id": "alpha", "title": "Alpha"], ["id": "shared", "title": "Bravo"]]
            let album: [String: Any] = [
                "id": id, "name": id, "songCount": 2, "duration": 20, "song": songs,
            ]
            data = try jsonResponse(payload: ["album": album])
        default: throw URLError(.unsupportedURL)
        }
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            )
        else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    private func searchResponse(query: [String: [String]]) throws -> Data {
        let offset = query["songOffset"]?.first.flatMap(Int.init)
        let songs: [[String: String]]
        switch catalog {
        case .paged:
            switch offset {
            case 0:
                songs = (1...500).reversed().map { ["id": "song-\($0)", "title": String(format: "Song %03d", $0)] }
            case 500: songs = [["id": "song-0", "title": "Song 000"]]
            case 501: songs = []
            default: throw URLError(.badServerResponse)
            }
        case .overlappingFolders:
            guard offset == 0 else { return try jsonResponse(payload: ["searchResult3": [:] as [String: Any]]) }
            switch query["musicFolderId"]?.first {
            case "one": songs = [["id": "common", "title": "Common"], ["id": "first", "title": "First"]]
            case "two": songs = [["id": "common", "title": "Common"]]
            default: throw URLError(.badServerResponse)
            }
        case .albumFallback:
            return Data(
                #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":30,"message":"Empty search is unavailable"}}}"#
                    .utf8)
        }
        return try jsonResponse(payload: ["searchResult3": ["song": songs]])
    }

    private func jsonResponse(payload: [String: Any]) throws -> Data {
        var response: [String: Any] = ["status": "ok", "version": "1.16.1"]
        response.merge(payload) { _, value in value }
        return try JSONSerialization.data(withJSONObject: ["subsonic-response": response])
    }
}

private enum SubsonicFixtureJSON {
    static let success = #"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#
    static let ping =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true}}"#
    static let legacyPing = #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonic":false}}"#
    static let oldPing = #"{"subsonic-response":{"status":"ok","version":"1.7.0","openSubsonic":false}}"#
    static let extensions =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"songLyrics","versions":[1]}]}}"#
    static let artists =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","artists":{"ignoredArticles":"The El La","index":[{"name":"J","artist":[{"id":"artist-1","name":"Juno Reyes","albumCount":1,"coverArt":"artist-cover"}]}]}}}"#
    static let artist =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","artist":{"id":"artist-1","name":"Juno Reyes","albumCount":1,"coverArt":"artist-cover","album":[]}}}"#
    static let albumObject =
        #"{"id":"album-1","name":"Open Roads","artist":"Juno Reyes","artistId":"artist-1","coverArt":"album-cover","songCount":1,"duration":205,"year":2024,"genre":"Folk","created":"2024-04-12T00:00:00Z"}"#
    static let songObject =
        #"{"id":"song-1","title":"Northbound","artist":"Juno Reyes","artistId":"artist-1","displayArtist":"Juno Reyes & Ada Mirren","artists":[{"id":"artist-1","name":"Juno Reyes"},{"id":"artist-2","name":"Ada Mirren"}],"album":"Open Roads","albumId":"album-1","coverArt":"song-cover","track":3,"discNumber":2,"duration":205,"suffix":"flac","bitRate":921,"bitDepth":24,"samplingRate":96000,"playCount":14,"starred":"2024-04-13T00:00:00Z","explicitStatus":"explicit"}"#
    static let albums =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","albumList2":{"album":["# + albumObject + #"]}}}"#
    static let album =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","album":{"id":"album-1","name":"Open Roads","artist":"Juno Reyes","artistId":"artist-1","coverArt":"album-cover","songCount":1,"duration":205,"year":2024,"genre":"Folk","song":["#
        + songObject + #"]}}}"#
    static let song = #"{"subsonic-response":{"status":"ok","version":"1.16.1","song":"# + songObject + #"}}"#
    static let search =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","searchResult3":{"artist":[{"id":"artist-1","name":"Juno Reyes","albumCount":1,"coverArt":"artist-cover"}],"album":["#
        + albumObject + #"],"song":["# + songObject + #"]}}}"#
    static let starred =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","starred2":{"artist":[{"id":"artist-1","name":"Juno Reyes","albumCount":1,"coverArt":"artist-cover","starred":"2024-04-14T00:00:00Z"}],"album":[{"id":"album-1","name":"Open Roads","artist":"Juno Reyes","coverArt":"album-cover","songCount":1,"duration":205,"created":"2024-04-01T00:00:00Z","starred":"2024-04-15T00:00:00Z"}],"song":["#
        + songObject + #",{"id":"song-undated","title":"Undated favorite","artist":"Juno Reyes"}]}}}"#
    static let similarSongs =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","similarSongs2":{"song":["# + songObject
        + #",{"id":"song-2","title":"Eastbound","artist":"Juno Reyes","artistId":"artist-1","duration":180,"coverArt":"recommendation-cover"},{"id":"song-2","title":"Eastbound","artist":"Juno Reyes"},{"id":"song-3","title":"Westbound","artist":"Juno Reyes"}]}}}"#
    static let sonicExtensions =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"sonicSimilarity","versions":[1]}]}}"#
    static let sonicMatches =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","sonicMatch":[{"entry":{"id":"song-1","title":"Northbound"},"similarity":1.0},{"entry":{"id":"other-album","title":"Northbound"},"similarity":1},{"entry":{"id":"sonic-1","title":"Night Ferry","artist":"Ada Mirren","duration":201},"similarity":0.95},{"entry":{"id":"sonic-2","title":"Harbor","artist":"Mira Lund"},"similarity":0.88}]}}"#
    static let noSonicMatches = #"{"subsonic-response":{"status":"ok","version":"1.16.1","sonicMatch":[]}}"#
    static let noSonicList = #"{"subsonic-response":{"status":"ok","version":"1.16.1","sonicMatch":null}}"#
    static let notFound =
        #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":70,"message":"Song not found"}}}"#
    static let folkSong =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","song":{"id":"song-1","title":"Northbound","artistId":"artist-1","genre":"Folk"}}}"#
    static let randomSongs =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","randomSongs":{"song":[{"id":"song-1","title":"Northbound"},{"id":"random-1","title":"Lanterns"}]}}}"#
    static let recentAlbums =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","albumList2":{"album":[{"id":"older","name":"Older play","artist":"Juno Reyes","songCount":1,"duration":180,"created":"2050-01-01T00:00:00Z","played":"2024-04-14T12:00:00Z"},{"id":"undated","name":"No playback date","artist":"Juno Reyes","songCount":1,"duration":180,"created":"2050-01-01T00:00:00Z"},{"id":"recent","name":"Recent play","artist":"Juno Reyes","songCount":1,"duration":180,"created":"2000-01-01T00:00:00Z","played":"2024-04-15T12:00:00Z"}]}}}"#
    static let transcodeDecision =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","transcodeDecision":{"canDirectPlay":false,"canTranscode":true,"transcodeParams":"codec%3Dmp3%26rate%3D192000%26tag%3DA%2BB%2FC","sourceStream":{"container":"flac","protocol":"http"},"transcodeStream":{"container":"mp3","protocol":"http"}}}}"#
    static let structuredLyrics =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","lyricsList":{"structuredLyrics":[{"lang":"eng","synced":true,"offset":250,"line":[{"start":1250,"value":"First line"},{"start":3500,"value":"Second line"},{"start":5250,"value":"Last line"}]}]}}}"#
    static let plainLyrics =
        #"{"subsonic-response":{"status":"ok","version":"1.16.1","lyrics":{"artist":"Juno Reyes","title":"Northbound","value":"First plain line\nSecond plain line"}}}"#
}
