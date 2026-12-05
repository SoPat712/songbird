import AllstarrAPI
import SongbirdModels
import Foundation
import HTTPTypes
import OpenAPIRuntime
@testable import ServerKit
import Testing

struct AllstarrServiceTests {
    @Test func concurrentDetailsCoalesceAndCache() async throws {
        let transport = AllstarrTestTransport { request in
            #expect(request.operationID == "getItemDetails")
            return .json(detailsJSON(try request.ids()))
        }
        let service = service(transport)
        async let first = service.details(for: ["one", "two", "one"])
        async let second = service.details(for: ["two", "three"])
        let (a, b) = await (first, second)
        #expect(Set(a.keys) == ["one", "two"])
        #expect(Set(b.keys) == ["two", "three"])
        #expect(a["one"]?.saved == true)
        let cached = await service.details(for: ["three", "one"])
        #expect(Set(cached.keys) == ["one", "three"])
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(Set(try request.ids()) == ["one", "two", "three"])
        #expect(request.request.headerFields[.authorization] == allstarrTestConnection.authorization)
        #expect(request.request.headerFields[HTTPField.Name(AllstarrHeaders.titleMarkers)!] == "none")
        #expect(request.baseURL == allstarrTestConnection.baseURL)
    }

    @Test func detailsSplitAtOneHundredIDs() async throws {
        let transport = AllstarrTestTransport { .json(detailsJSON(try $0.ids())) }
        let service = service(transport)
        let ids = (0..<101).map { "song-\($0)" }
        let values = await service.details(for: ids)
        #expect(Set(values.keys) == Set(ids))
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(try requests.map { try $0.ids().count }.sorted() == [1, 100])
    }

    @Test func missingDetailsAreCachedAndEventsCanInvalidateThem() async throws {
        let transport = AllstarrTestTransport { request in
            if request.number == 1 { return .json(#"{"items":[],"missing":["missing"]}"#) }
            return .json(detailsJSON(try request.ids()))
        }
        let service = service(transport)
        #expect(await service.details(for: ["missing"]).isEmpty)
        #expect(await service.details(for: ["missing"]).isEmpty)
        #expect(await transport.requests.count == 1)
        await service.invalidateDetails(for: ["missing"])
        #expect(await service.details(for: ["missing"])["missing"] != nil)
        #expect(await transport.requests.count == 2)
    }

    @Test func invalidationDuringFetchDiscardsStaleFacts() async throws {
        let gate = AllstarrTestGate()
        let transport = AllstarrTestTransport { request in
            if request.number == 1 { await gate.wait() }
            return .json(detailsJSON(try request.ids(), saved: request.number > 1))
        }
        let service = service(transport)
        let pending = Task { await service.details(for: ["song"]) }
        try await transport.waitForRequests(1)
        await service.invalidateDetails(for: ["song"])
        await gate.open()
        #expect(await pending.value["song"]?.saved == true)
        #expect(await service.details(for: ["song"])["song"]?.saved == true)
        #expect(await transport.requests.count == 2)
    }

    @Test func resyncDropsAllDetails() async throws {
        let transport = AllstarrTestTransport { .json(detailsJSON(try $0.ids())) }
        let service = service(transport)
        _ = await service.details(for: ["one", "two"])
        await service.invalidateAllDetails()
        _ = await service.details(for: ["one", "two"])
        #expect(await transport.requests.count == 2)
    }

    @Test func unsupportedCapabilitiesNeverRequest() async throws {
        let transport = AllstarrTestTransport { _ in
            Issue.record("Unsupported features must not make requests")
            return .json("{}")
        }
        let service = service(transport, capabilities: .init(serverVersion: "1", apiVersion: 1, features: [:]))
        let revision = AllstarrLyricsRevision(personal: nil, household: nil)
        #expect(await service.details(for: ["song"]).isEmpty)
        #expect(try await service.providerIcon(id: "source") == nil)
        #expect(try await service.playback(requestId: "request") == nil)
        #expect(try await service.currentPlayback() == nil)
        #expect(try await service.lyricsSources(itemId: "song") == nil)
        #expect(try await service.pinLyricsSource(itemId: "song", sourceId: "source", revision: revision) == nil)
        #expect(try await service.clearLyricsSource(itemId: "song", revision: revision) == nil)
        #expect(try await service.match(itemId: "song") == nil)
        #expect(try await service.setMatch(itemId: "song", candidateId: "candidate", revision: "rev") == nil)
        #expect(try await service.rejectMatch(itemId: "song", revision: "rev") == nil)
        #expect(try await service.clearMatch(itemId: "song", revision: "rev") == nil)
        #expect(try await service.report(kind: .other, note: " ") == nil)
        #expect(try await service.mixes().isEmpty)
        #expect(try await service.mixItems(mixId: "mix").isEmpty)
        #expect(await service.mixCoverURL(mixId: "mix") == nil)
        let releases = try await service.releases()
        #expect(releases.releases.isEmpty && releases.followedArtists.isEmpty)
        #expect(try await service.follow(artistId: "artist") == nil)
        #expect(try await service.unfollow(artistId: "artist") == nil)
        #expect(try await service.searchLyrics("q", limit: 100).isEmpty)
        #expect(try await service.appearances(of: "album").isEmpty)
        #expect(try await service.similarAlbums(to: "album").isEmpty)
        #expect(await transport.requests.isEmpty)
    }

    @Test func absentCapabilitiesAndPlainJellyfinNeverRequest() async throws {
        let transport = AllstarrTestTransport { _ in
            Issue.record("Plain Jellyfin must not receive allstarr requests")
            return .json("{}")
        }
        let absent = service(transport, capabilities: nil)
        #expect(await absent.details(for: ["song"]).isEmpty)
        var connection = allstarrTestConnection
        connection = JellyfinConnection(
            baseURL: connection.baseURL, authorization: connection.authorization,
            deviceId: connection.deviceId, userId: connection.userId, isAllstarr: false
        )
        let plain = AllstarrService(connection: connection, capabilities: allstarrTestCapabilities, transport: transport)
        #expect(try await plain.currentPlayback() == nil)
        #expect(await transport.requests.isEmpty)
    }

    @Test func lyricsAndMatchWritesSurfaceConflict() async throws {
        let transport = AllstarrTestTransport { _ in
            .json(#"{"code":"conflict","error":"Reload the current revision."}"#, status: .conflict)
        }
        let service = service(transport)
        let revision = AllstarrLyricsRevision(personal: .init(id: "pin", revision: 9), household: nil)
        await #expect(throws: AllstarrServiceError.conflict) {
            try await service.pinLyricsSource(itemId: "song", sourceId: "source", revision: revision)
        }
        await #expect(throws: AllstarrServiceError.conflict) {
            try await service.clearLyricsSource(itemId: "song", revision: revision)
        }
        await #expect(throws: AllstarrServiceError.conflict) {
            try await service.setMatch(itemId: "song", candidateId: "candidate", revision: "opaque")
        }
        await #expect(throws: AllstarrServiceError.conflict) {
            try await service.rejectMatch(itemId: "song", revision: "opaque")
        }
        await #expect(throws: AllstarrServiceError.conflict) {
            try await service.clearMatch(itemId: "song", revision: "opaque")
        }
        #expect(await transport.requests.count == 5)
    }

    @Test func currentMatchCanBeRejectedWithoutAlternativeCandidates() async throws {
        let transport = AllstarrTestTransport { request in
            if request.operationID == "getItemMatch" {
                return .json(#"""
                {"state":"matched","confidence":0.71,"authority":"automatic",
                 "current":{"candidateId":"current","title":"Live version","artist":"Artist","album":null,
                            "durationMs":null,"isrc":null,"provider":{"id":"orbit","name":"Orbit","iconUrl":null},
                            "isExternal":true,"confidence":0.71,"reasons":[]},
                 "candidates":[],"revision":"current-revision"}
                """#)
            }
            #expect(request.operationID == "rejectItemMatch")
            #expect(request.request.method == .post)
            // Every feature is on in these tests, v2's match among them, so the call goes to its v2 route.
            #expect(request.request.path == "/allstarr/v2/tracks/song/match/reject")
            let body = try JSONDecoder().decode([String: String].self, from: request.body)
            #expect(body == ["expectedRevision": "current-revision"])
            return .json(#"{"state":"unmatched","confidence":null,"authority":"personal","current":null,"candidates":[],"revision":"rejected-revision"}"#)
        }
        let service = service(transport)
        let review = try #require(try await service.match(itemId: "song"))
        #expect(review.current?.id == "current")
        #expect(review.candidates.isEmpty)

        let rejected = try #require(try await service.rejectMatch(itemId: "song", revision: review.revision))

        #expect(rejected.current == nil)
        #expect(rejected.authority == "personal")
        #expect(rejected.revision == "rejected-revision")
        #expect(await transport.requests.map(\.operationID) == ["getItemMatch", "rejectItemMatch"])
    }

    @Test func errorsDecodeAndNotFoundReturnsNil() async throws {
        let missing = service(AllstarrTestTransport { _ in
            .json(#"{"code":"not_found","error":"Unknown occurrence."}"#, status: .notFound)
        })
        #expect(try await missing.currentPlayback() == nil)
        let unavailable = service(AllstarrTestTransport { _ in
            .json(#"{"code":"unavailable","error":"Try later."}"#, status: .serviceUnavailable)
        })
        await #expect(throws: AllstarrServiceError.unavailable) { try await unavailable.currentPlayback() }
        let forbidden = service(AllstarrTestTransport { _ in
            .json(#"{"code":"forbidden","error":"Listener token required."}"#, status: .forbidden)
        })
        await #expect(throws: AllstarrServiceError.server(statusCode: 403, code: "forbidden", message: "Listener token required.")) {
            try await forbidden.currentPlayback()
        }
    }

    @Test func lyricsRevisionRoundTripsBothLayersAsNumbers() async throws {
        let transport = AllstarrTestTransport { request in
            if request.operationID == "getLyricsSources" {
                return .json(#"{"sources":[{"sourceId":"local","format":null,"preview":null}],"chosen":null,"revision":{"personal":{"id":"p","revision":7},"household":{"id":"h","revision":12}}}"#)
            }
            let body = try JSONDecoder().decode(LyricsWrite.self, from: request.body)
            #expect(body.sourceId == "local")
            #expect(body.expectedRevision.personal == .init(id: "p", revision: 7))
            #expect(body.expectedRevision.household == .init(id: "h", revision: 12))
            return .json(#"{"chosen":{"sourceId":"local","layer":"personal"},"revision":{"personal":{"id":"p","revision":8},"household":{"id":"h","revision":12}}}"#)
        }
        let service = service(transport)
        let review = try #require(try await service.lyricsSources(itemId: "song"))
        #expect(review.sources.first?.format == nil && review.sources.first?.preview == nil)
        let saved = try await service.pinLyricsSource(itemId: "song", sourceId: "local", revision: review.revision)
        #expect(saved?.revision.personal?.revision == 8)
        #expect(saved?.chosen?.layer == "personal")
    }

    @Test func mixItemsPreserveOrderAndMapPlayableTracks() async throws {
        let transport = AllstarrTestTransport { request in
            #expect(request.operationID == "listMixItems")
            return .json(#"""
            {"mixId":"mix","updatedAt":null,"items":[
              {"itemId":"ext-song","title":"First","artist":"Ada","album":"Roads","albumId":"album/one","artistId":"artist-one","durationMs":205250,"isExternal":true,"provider":null,"reason":"Favourite"},
              {"itemId":"native","title":"Second","artist":"Lee","album":"Other","albumId":null,"artistId":null,"durationMs":null,"isExternal":false,"provider":null,"reason":""}
            ]}
            """#)
        }
        let service = service(transport)
        let tracks = try await service.mixItems(mixId: "mix")
        #expect(tracks.map(\.id) == ["ext-song", "native"])
        let first = try #require(tracks.first)
        #expect(first.title == "First" && first.artist == "Ada" && first.album == "Roads")
        #expect(first.artistId == "artist-one" && first.albumId == "album/one")
        #expect(first.duration == 205.25)
        #expect(first.artworkURL?.absoluteString.contains("/jellyfin/Items/album%2Fone/Images/Primary?") == true)
        #expect(first.artworkURL?.absoluteString.contains("fillWidth=600") == true)
        // Without an album the song's own image is used (streamed songs have no album record).
        #expect(tracks.last?.duration == nil)
        #expect(tracks.last?.artworkURL?.absoluteString.contains("/jellyfin/Items/native/Images/Primary?") == true)
    }

    @Test func lyricSearchMapsUTF16HighlightsAndNeighbouringLines() async throws {
        let transport = AllstarrTestTransport { request in
            #expect(request.operationID == "searchLyrics")
            let url = try #require(URL(string: "https://music.example" + (request.request.path ?? "")))
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.first { $0.name == "q" }?.value == "Hello")
            #expect(query?.first { $0.name == "limit" }?.value == "12")
            return .json(#"""
            {"results":[{"itemId":"song","title":"Northbound","artist":"Ada","album":"Roads","albumId":"album","isExternal":true,
              "line":{"text":"🎵 Hello world","startMs":1000,"endMs":2400,"before":"Before","after":"After"},
              "highlights":[{"start":3,"length":5}],"score":0.9,"source":{"id":"local","name":"Local"}}],"truncated":false}
            """#)
        }
        let hits = try await service(transport).searchLyrics("  Hello\n", limit: 12)
        let hit = try #require(hits.first)
        #expect(hit.itemId == "song" && hit.title == "Northbound" && hit.artist == "Ada")
        #expect(hit.album == "Roads" && hit.albumId == "album" && hit.isExternal)
        #expect(hit.startMs == 1_000 && hit.endMs == 2_400)
        #expect(hit.before == "Before" && hit.after == "After")
        #expect(hit.highlights == [NSRange(location: 3, length: 5)])
        #expect((hit.text as NSString).substring(with: hit.highlights[0]) == "Hello")
        #expect(hit.score == 0.9 && hit.source.id == "local" && hit.source.name == "Local")
    }

    @Test func providerIconsRevalidateDiskCacheAcrossServiceInstances() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
        let transport = AllstarrTestTransport { request in
            #expect(request.operationID == "getProviderIcon")
            if request.number == 1 {
                #expect(request.request.headerFields[.ifNoneMatch] == nil)
                return .init(status: .ok, data: bytes, contentType: "image/svg+xml", etag: "\"v1\"")
            }
            #expect(request.request.headerFields[.ifNoneMatch] == "\"v1\"")
            return .init(status: .notModified, data: nil, contentType: nil, etag: "\"v1\"")
        }
        let first = AllstarrService(connection: allstarrTestConnection, capabilities: allstarrTestCapabilities, transport: transport, iconCacheDirectory: directory)
        #expect(try await first.providerIcon(id: "source") == bytes)
        let next = AllstarrService(connection: allstarrTestConnection, capabilities: allstarrTestCapabilities, transport: transport, iconCacheDirectory: directory)
        #expect(try await next.providerIcon(id: "source") == bytes)
        #expect(await transport.requests.count == 2)
    }

    @Test func providerURLsAreAbsoluteAndPreserveTheServerMount() async throws {
        let transport = AllstarrTestTransport { _ in
            .json(#"{"items":[{"id":"song","isExternal":true,"provider":{"id":"source","name":"Source","iconUrl":"/allstarr/v1/providers/source/icon"},"audio":{"codec":"flac","bitDepth":24,"sampleRate":96000,"bitrate":2304000},"explicit":null,"saved":false,"keep":{"state":"inProgress","progress":0.4},"match":{"state":"matched","confidence":0.9,"authority":"personal"},"lyrics":{"available":true,"format":"word","source":"local"}}],"missing":[]}"#)
        }
        let value = try #require(await service(transport).details(for: ["song"])["song"])
        #expect(value.provider?.iconURL?.absoluteString == "https://music.example/jellyfin/allstarr/v1/providers/source/icon")
        #expect(value.audio?.sampleRate == 96_000 && value.audio?.bitDepth == 24 && value.audio?.bitrate == 2_304_000)
        #expect(value.explicit == nil && value.isExternal)
        #expect(value.keep.state == .inProgress && value.keep.progress == 0.4)
        #expect(value.match?.authority == "personal" && value.lyrics.format == .word)
    }

    @Test func releasesAndFollowResponsesUseTheJellyfinArtistPicture() async throws {
        let transport = AllstarrTestTransport { request in
            switch request.operationID {
            case "listReleases":
                return .json(#"""
                {
                  "releases": [{
                    "releaseId":"release-1","title":"Tidewater","kind":"album","releaseDate":"2026-11-09",
                    "artist":{"artistId":"abc","name":"The Tidelines","imageUrl":"/Items/abc/Images/Primary?tag=t1"},
                    "albumId":"album-1","coverUrl":"/allstarr/v1/releases/release-1/cover"
                  }],
                  "followedArtists": [{"artistId":"abc","name":"The Tidelines","imageUrl":"/Items/abc/Images/Primary?tag=t1"}]
                }
                """#)
            case "followArtist":
                return .json(#"{"followed":true,"artist":{"artistId":"abc","name":"The Tidelines","imageUrl":"/Items/abc/Images/Primary?tag=t1"}}"#)
            case "unfollowArtist":
                return .json(#"{"followed":false,"artist":{"artistId":"abc","name":"The Tidelines","imageUrl":"/Items/abc/Images/Primary?tag=t1"}}"#)
            default:
                Issue.record("Unexpected release or follow request")
                return .json("{}")
            }
        }
        let service = service(transport)
        let expected = AllstarrReleaseArtist(
            artistId: "abc", name: "The Tidelines",
            imageURL: URL(string: "https://music.example/jellyfin/Items/abc/Images/Primary?fillWidth=600&quality=90&tag=t1")
        )

        let inbox = try await service.releases()
        let followed = try await service.follow(artistId: "abc")
        let unfollowed = try await service.unfollow(artistId: "abc")

        #expect(inbox.followedArtists == [expected])
        #expect(inbox.releases.first?.artist == expected)
        #expect(followed == expected && unfollowed == expected)
        #expect(expected.imageURL == JellyfinLibrary(connection: allstarrTestConnection).artworkURL(itemId: "abc", tag: "t1"))
        #expect(await transport.requests.count == 3)
    }

    @Test(arguments: [
        "/allstarr/v1/artists/service-artist/image",
        "https://music.example/jellyfin/allstarr/v1/artists/service-artist/image",
    ])
    func releaseArtistPicturesResolveAsAllstarrResources(path: String) async {
        let transport = AllstarrTestTransport { _ in .json("{}") }
        let artist = await service(transport).releaseArtist(.init(name: "Low Hum", imageUrl: path))

        #expect(artist.artistId == nil)
        #expect(artist.imageURL == URL(string: "https://music.example/jellyfin/allstarr/v1/artists/service-artist/image"))
        #expect(await transport.requests.isEmpty)
    }

    @Test(arguments: [nil, "", "https://elsewhere.example/image.jpg"] as [String?])
    func missingOrOffServerReleaseArtistPicturesStayAbsent(path: String?) async {
        let transport = AllstarrTestTransport { _ in .json("{}") }
        let artist = await service(transport).releaseArtist(.init(artistId: "abc", name: "The Tidelines", imageUrl: path))

        #expect(artist == AllstarrReleaseArtist(artistId: "abc", name: "The Tidelines"))
        #expect(artist.imageURL == nil)
        #expect(await transport.requests.isEmpty)
    }

    @Test func oldReleaseArtistSnapshotsStillRestoreFollowsAndReleases() throws {
        let follows = try JSONDecoder().decode(
            [CachedReleaseArtist].self, from: Data(#"[{"artistId":"abc","name":"The Tidelines"},{"name":"Low Hum"}]"#.utf8)
        )
        let artists = [AllstarrReleaseArtist](snapshot: follows)
        #expect(artists == [
            AllstarrReleaseArtist(artistId: "abc", name: "The Tidelines"),
            AllstarrReleaseArtist(artistId: nil, name: "Low Hum"),
        ])
        #expect(artists.allSatisfy { $0.imageURL == nil })

        let release = try JSONDecoder().decode(CachedRelease.self, from: Data(#"""
        {
          "id":"release-1","title":"Tidewater","kind":"album","date":"2026-11-09",
          "artist":{"artistId":"abc","name":"The Tidelines"},"albumId":"album-1","coverURL":null
        }
        """#.utf8))
        #expect(AllstarrRelease(snapshot: release).artist == artists.first)
    }

    @Test func releaseArtistSnapshotsPreservePicturesInFollowsAndReleases() throws {
        let artist = AllstarrReleaseArtist(
            artistId: "abc", name: "The Tidelines",
            imageURL: URL(string: "https://music.example/jellyfin/Items/abc/Images/Primary?fillWidth=600&quality=90&tag=t1")
        )
        let follows = try JSONDecoder().decode(
            [CachedReleaseArtist].self, from: JSONEncoder().encode([artist].snapshot)
        )
        #expect([AllstarrReleaseArtist](snapshot: follows) == [artist])

        let release = AllstarrRelease(
            id: "release-1", title: "Tidewater", kind: "album", date: "2026-11-09", artist: artist,
            albumId: "album-1", coverURL: nil
        )
        let restored = try JSONDecoder().decode(CachedRelease.self, from: JSONEncoder().encode(release.snapshot))
        #expect(AllstarrRelease(snapshot: restored) == release)
    }

    @MainActor @Test func unsupportedEventsDoNotStart() {
        let transport = AllstarrTestTransport { _ in .json("{}") }
        let events = AllstarrEvents(service: service(transport, capabilities: nil))
        events.start()
        #expect(!events.isRunning && !events.isConnected)
        events.stop()
    }

    private func service(_ transport: AllstarrTestTransport, capabilities: AllstarrCapabilities? = allstarrTestCapabilities) -> AllstarrService {
        AllstarrService(connection: allstarrTestConnection, capabilities: capabilities, transport: transport)
    }
}

private extension AllstarrEventParser {
    mutating func frames(for text: String) -> [Output] {
        var frames: [Output] = []
        for byte in Data(text.utf8) { frames += self.frames(byte) }
        return frames
    }
}

struct AllstarrEventParserTests {
    @Test func chunkBoundariesCommentsAndMultilineData() {
        let text = "\u{feff}: ping\r\nevent: ready\r\ndata: {}\r\n\r\n"
            + "event: keep.updated\ndata: {\"itemId\":\"café🎵\",\ndata: \"state\":\"inProgress\",\"progress\":0.5}\n\n"
            + ": ping\n\nevent: match.updated\ndata: {\"itemId\":\"song\",\"state\":\"matched\"}\n\n"
        let bytes = Data(text.utf8)
        for chunkSize in [1, 2, 7, bytes.count] {
            var parser = AllstarrEventParser()
            var events: [AllstarrEvent] = []
            for start in stride(from: 0, to: bytes.count, by: chunkSize) {
                events += parser.append(bytes.subdata(in: start..<min(start + chunkSize, bytes.count)))
            }
            #expect(events == [
                .resync, .keepUpdated(itemId: "café🎵", state: .inProgress, progress: 0.5),
                .matchUpdated(itemId: "song", state: "matched"),
            ])
        }
    }

    @Test func allEventTypesAndEveryReadyProduceResync() {
        var parser = AllstarrEventParser()
        let text = """
        event: ready
        data: {}

        event: lyrics.updated
        data: {"itemId":"song","revision":{"personal":{"id":"pin","revision":2},"household":null}}

        event: mix.updated
        data: {"mixId":"daily-1","playlistId":"playlist-daily-1"}

        event: releases.updated
        data: {"count":4}

        event: playback.updated
        data: {"itemId":"song"}

        event: ready
        data: {}


        """
        #expect(parser.append(Data(text.utf8)) == [
            .resync,
            .lyricsUpdated(itemId: "song", revision: .init(personal: .init(id: "pin", revision: 2), household: nil)),
            .mixUpdated(mixId: "daily-1", playlistId: "playlist-daily-1"), .releasesUpdated(count: 4),
            .playbackUpdated(itemId: "song"), .resync,
        ])
    }

    @Test func libraryEventsCarryStateProgressAndTheLibraryId() {
        var parser = AllstarrEventParser()
        let text = """
        event: library.addition.updated
        data: {"id":"add-1","itemId":"ext-song","state":"adding","progress":0.4}

        event: library.addition.updated
        data: {"id":"add-1","itemId":"ext-song","state":"added","libraryItemId":"jf-song"}

        event: library.request.updated
        data: {"id":"req-1","itemId":"ext-album","state":"declined"}

        event: library.request.updated
        data: {"id":"req-2","itemId":"ext-album","state":"none"}

        event: library.addition.updated
        data: {"id":7,"itemId":"ext-other","state":"failed","reason":"noSource"}

        event: library.addition.updated
        data: {"id":"add-2","itemId":"ext-song","state":"somethingNew"}

        event: library.request.updated
        data: {"itemId":"ext-album","state":"requested"}


        """
        #expect(parser.append(Data(text.utf8)) == [
            .libraryAdditionUpdated(id: "add-1", itemId: "ext-song", state: .adding, progress: 0.4),
            .libraryAdditionUpdated(id: "add-1", itemId: "ext-song", state: .added, libraryItemId: "jf-song"),
            .libraryRequestUpdated(id: "req-1", itemId: "ext-album", state: .declined),
            .libraryRequestUpdated(id: "req-2", itemId: "ext-album", state: .notAdded),
            .libraryAdditionUpdated(id: "7", itemId: "ext-other", state: .failed, reason: "noSource"),
        ])
    }

    /// The names and states allstarr shipped (b066f17b): libraryAddition.updated / libraryRequest.updated, with
    /// waitingForApproval, done and cancelled.
    @Test func shippedLibraryEventNamesAndStates() {
        var parser = AllstarrEventParser()
        let text = """
        event: libraryAddition.updated
        data: {"id":"add-1","itemId":"ext-allstarr-song-1","unit":"song","state":"adding","reason":""}

        event: libraryAddition.updated
        data: {"id":"add-1","itemId":"ext-allstarr-song-1","unit":"song","state":"done","reason":""}

        event: libraryRequest.updated
        data: {"id":"req-1","itemId":"ext-allstarr-song-2","unit":"album","state":"waitingForApproval","reason":""}

        event: libraryRequest.updated
        data: {"id":"req-1","itemId":"ext-allstarr-song-2","unit":"album","state":"cancelled","reason":""}


        """
        #expect(parser.append(Data(text.utf8)) == [
            .libraryAdditionUpdated(id: "add-1", itemId: "ext-allstarr-song-1", state: .adding, reason: ""),
            .libraryAdditionUpdated(id: "add-1", itemId: "ext-allstarr-song-1", state: .added, reason: ""),
            .libraryRequestUpdated(id: "req-1", itemId: "ext-allstarr-song-2", state: .requested),
            .libraryRequestUpdated(id: "req-1", itemId: "ext-allstarr-song-2", state: .notAdded),
        ])
    }

    /// A streamed song's loudness, measured while it plays: the event carries the song with its new value,
    /// and reaches the app once per id the song answers to. Other changes to a song are not this event's to tell.
    @Test func aMeasuredLoudnessReachesTheSongByEveryIdItIsKnownBy() {
        var parser = AllstarrEventParser()
        let text = """
        id: 7
        event: track.updated
        data: {"track":{"id":"trk_1","aliases":["ext-deezer-song-1"],"libraryItemId":null,"title":"Walk","trackGainDb":-9.4},"changed":["loudness"]}

        id: 8
        event: track.updated
        data: {"track":{"id":"trk_2","aliases":[],"trackGainDb":-3},"changed":["artwork"]}

        id: 9
        event: track.updated
        data: {"track":{"id":"trk_3","aliases":[],"trackGainDb":null},"changed":["loudness"]}

        """
        let outputs = Data(text.utf8).flatMap { parser.frames($0) }
        #expect(outputs == [
            .event(.trackLoudnessUpdated(itemId: "trk_1", trackGain: -9.4)),
            .event(.trackLoudnessUpdated(itemId: "ext-deezer-song-1", trackGain: -9.4)),
        ])
    }

    /// v2's stream: a song comes with every id it answers to, frames carry ids, and "ready" and "resync" are
    /// different things.
    @Test func v2EventsReachTheSongByEveryIdItIsKnownBy() {
        var parser = AllstarrEventParser()
        let text = """
        id: 41
        event: keep.updated
        data: {"trackId":"trk_1","aliases":["ext-deezer-song-1","library-1"],"state":"inProgress","progress":0.25}

        id: 42
        event: match.updated
        data: {"trackId":"trk_1","aliases":["ext-deezer-song-1"],"state":"matched"}

        id: 43
        event: lyrics.updated
        data: {"trackId":"trk_2","aliases":[],"revision":{"personal":null,"household":null}}

        id: 44
        event: playback.updated
        data: {"trackId":"trk_1","aliases":["ext-deezer-song-1"]}

        id: 45
        event: mix.updated
        data: {"mixId":"mix_c5c69af052e24d07a5d39c1c1d6f0f11","playlistId":"pl_1","playlistLibraryId":"jellyfin-playlist"}

        id: 46
        event: libraryAddition.updated
        data: {"row":{"id":"add-1","itemId":"ext-deezer-song-1","unit":"song","state":"done","reason":"","libraryItemId":"library-1"}}

        id: 47
        event: libraryRequest.updated
        data: {"row":{"id":"req-1","itemId":"ext-deezer-album-2","unit":"album","state":"waitingForApproval","reason":""}}

        id: 48
        event: preferences.updated
        data: {"field":"libraries"}

        id: 49
        event: track.updated
        data: {"track":{"id":"trk_1"}}

        id: 50
        event: ready
        data: {}


        """
        var frames: [AllstarrEventParser.Output] = []
        for byte in Data(text.utf8) { frames += parser.frames(byte) }
        #expect(frames == [
            .event(.keepUpdated(itemId: "trk_1", state: .inProgress, progress: 0.25)),
            .event(.keepUpdated(itemId: "ext-deezer-song-1", state: .inProgress, progress: 0.25)),
            .event(.keepUpdated(itemId: "library-1", state: .inProgress, progress: 0.25)),
            .event(.matchUpdated(itemId: "trk_1", state: "matched")),
            .event(.matchUpdated(itemId: "ext-deezer-song-1", state: "matched")),
            .event(.lyricsUpdated(itemId: "trk_2", revision: .init(personal: nil, household: nil))),
            .event(.playbackUpdated(itemId: "trk_1")), .event(.playbackUpdated(itemId: "ext-deezer-song-1")),
            // The playlist page opens by the media server's id, not allstarr's own.
            .event(.mixUpdated(mixId: "mix_c5c69af052e24d07a5d39c1c1d6f0f11", playlistId: "jellyfin-playlist")),
            .event(.libraryAdditionUpdated(id: "add-1", itemId: "ext-deezer-song-1", state: .added, libraryItemId: "library-1", reason: "")),
            .event(.libraryRequestUpdated(id: "req-1", itemId: "ext-deezer-album-2", state: .requested)),
            .event(.preferencesUpdated(field: "libraries")),
            .ready,
        ])
        // The cursor is the last frame's id, whether or not its event was one this build reads.
        #expect(parser.lastEventID == "50")

        #expect(parser.frames(for: "id: 51\nevent: resync\ndata: {}\n\n") == [.resync])
        #expect(parser.lastEventID == "51")
    }

    @Test func aMixIsTheSameMixInEitherSpelling() {
        #expect(AllstarrMixID.spellings(of: "mix_c5c69af052e24d07a5d39c1c1d6f0f11")
            == ["mix_c5c69af052e24d07a5d39c1c1d6f0f11", "c5c69af0-52e2-4d07-a5d3-9c1c1d6f0f11"])
        #expect(AllstarrMixID.spellings(of: "C5C69AF0-52E2-4D07-A5D3-9C1C1D6F0F11")
            == ["C5C69AF0-52E2-4D07-A5D3-9C1C1D6F0F11", "mix_c5c69af052e24d07a5d39c1c1d6f0f11"])
        // Anything else is itself alone.
        #expect(AllstarrMixID.spellings(of: "daily-1") == ["daily-1"])
    }

    @Test func anIdOfAnyTypeDoesNotStopOtherEventsDecoding() {
        var parser = AllstarrEventParser()
        let text = "event: keep.updated\ndata: {\"id\":{\"sequence\":3},\"itemId\":\"song\",\"state\":\"kept\"}\n\n"
        #expect(parser.append(Data(text.utf8)) == [.keepUpdated(itemId: "song", state: .kept, progress: nil)])
    }

    @Test func malformedUnknownAndIncompleteFramesDoNotPublish() {
        var parser = AllstarrEventParser()
        let ignored = "event: unknown\ndata: {}\n\nevent: keep.updated\ndata: invalid\n\n"
            + "event: match.updated\ndata: {}\n\nevent: playback.updated\ndata: {\"itemId\":\"song\"}"
        #expect(parser.append(Data(ignored.utf8)).isEmpty)
        #expect(parser.append(Data("\n\n".utf8)) == [.playbackUpdated(itemId: "song")])
    }

    @Test func carriageReturnFramingAndEmptyFields() {
        var parser = AllstarrEventParser()
        #expect(parser.append(Data("event: ready\rdata: {}\r\r: ping\r\r".utf8)) == [.resync])
        #expect(parser.append(Data("event\ndata\n\n".utf8)).isEmpty)
    }

    @Test func oversizedFramesAreDiscardedUntilTheirBlankLine() {
        var parser = AllstarrEventParser()
        let oversized = "event: keep.updated\ndata: " + String(repeating: "x", count: 256 * 1024)
            + "\nevent: ready\ndata: {}\n\n"
        #expect(parser.append(Data(oversized.utf8)).isEmpty)
        #expect(parser.append(Data("event: ready\ndata: {}\n\n".utf8)) == [.resync])
    }
}

private let allstarrTestConnection = JellyfinConnection(
    baseURL: URL(string: "https://music.example/jellyfin")!,
    authorization: #"MediaBrowser Client="Songbird", DeviceId="device-1", Token="test-token""#,
    deviceId: "device-1", userId: "user-1", isAllstarr: true
)

// Every v1 feature: these tests answer through the generated client's transport, which v2's own readers don't use
// (AllstarrTrackFactsTests, AllstarrMixesTests and AllstarrDiscoveryTests cover those).
private let allstarrTestCapabilities = AllstarrCapabilities(
    serverVersion: "1", apiVersion: 1,
    features: Dictionary(uniqueKeysWithValues: AllstarrCapabilities.Feature.allCases
        .filter { !allstarrOwnReaderFeatures.contains($0) }.map { ($0.rawValue, true) })
)

private struct LyricsWrite: Decodable {
    let sourceId: String
    let expectedRevision: AllstarrLyricsRevision
}

private func detailsJSON(_ ids: [String], saved: Bool = true) -> String {
    let items = ids.map { id in
        #"{"id":"\#(id)","isExternal":false,"provider":null,"audio":null,"explicit":null,"saved":\#(saved),"keep":{"state":"none","progress":null},"match":null,"lyrics":{"available":false,"format":null,"source":null}}"#
    }
    return "{\"items\":[\(items.joined(separator: ","))],\"missing\":[]}"
}

private actor AllstarrTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private actor AllstarrTestTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let body: Data
        let baseURL: URL
        let operationID: String
        let number: Int

        func ids() throws -> [String] {
            struct DetailsBody: Decodable { let ids: [String] }
            return try JSONDecoder().decode(DetailsBody.self, from: body).ids
        }
    }

    struct Reply: Sendable {
        let status: HTTPResponse.Status
        let data: Data?
        let contentType: String?
        let etag: String?

        static func json(_ value: String, status: HTTPResponse.Status = .ok) -> Reply {
            .init(status: status, data: Data(value.utf8), contentType: "application/json", etag: nil)
        }
    }

    private(set) var requests: [RecordedRequest] = []
    private let reply: @Sendable (RecordedRequest) async throws -> Reply

    init(reply: @escaping @Sendable (RecordedRequest) async throws -> Reply) {
        self.reply = reply
    }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        let data = if let body { try await Data(collecting: body, upTo: 1_000_000) } else { Data() }
        let recorded = RecordedRequest(request: request, body: data, baseURL: baseURL, operationID: operationID, number: requests.count + 1)
        requests.append(recorded)
        let result = try await reply(recorded)
        var response = HTTPResponse(status: result.status)
        response.headerFields[.contentType] = result.contentType
        response.headerFields[.eTag] = result.etag
        return (response, result.data.map { HTTPBody($0) })
    }

    func waitForRequests(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while requests.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(requests.count >= count)
    }
}
