import AllstarrAPI
import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct AllstarrServiceTests {
    @Test func concurrentDetailsCoalesceAndCache() async throws {
        let server = AllstarrTestServer { .facts($0.ids) }
        let service = server.service()
        async let first = service.details(for: ["one", "two", "one"])
        async let second = service.details(for: ["two", "three"])
        let (a, b) = await (first, second)
        #expect(Set(a.keys) == ["one", "two"])
        #expect(Set(b.keys) == ["two", "three"])
        #expect(a["one"]?.saved == true)
        let cached = await service.details(for: ["three", "one"])
        #expect(Set(cached.keys) == ["one", "three"])
        let requests = server.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(Set(request.ids) == ["one", "two", "three"])
        #expect(request.request.url?.path(percentEncoded: false) == "/jellyfin/allstarr/v1/tracks/facts")
        #expect(request.request.value(forHTTPHeaderField: "Authorization") == allstarrTestConnection.authorization)
        #expect(request.request.value(forHTTPHeaderField: AllstarrHeaders.titleMarkers) == "none")
    }

    @Test func detailsSplitAtOneHundredIDs() async throws {
        let server = AllstarrTestServer { .facts($0.ids) }
        let ids = (0..<101).map { "song-\($0)" }
        let values = await server.service().details(for: ids)
        #expect(Set(values.keys) == Set(ids))
        let requests = server.requests
        #expect(requests.count == 2)
        #expect(requests.map(\.ids.count).sorted() == [1, 100])
    }

    @Test func missingDetailsAreCachedAndEventsCanInvalidateThem() async throws {
        let server = AllstarrTestServer { request in
            request.number == 1 ? .tracks([], missing: ["missing"]) : .facts(request.ids)
        }
        let service = server.service()
        #expect(await service.details(for: ["missing"]).isEmpty)
        #expect(await service.details(for: ["missing"]).isEmpty)
        #expect(server.requests.count == 1)
        await service.invalidateDetails(for: ["missing"])
        #expect(await service.details(for: ["missing"])["missing"] != nil)
        #expect(server.requests.count == 2)
    }

    /// A batch the server refuses (one id it can't read fails all of them) leaves its songs unknown, to be asked
    /// again: nothing is cached and no other route is tried.
    @Test func aRefusedBatchIsAskedAgainLater() async throws {
        let server = AllstarrTestServer { request in
            request.number == 1
                ? .init(status: 400, body: #"{"code":"bad_request","error":"Unreadable id."}"#) : .facts(request.ids)
        }
        let service = server.service()
        #expect(await service.details(for: ["song"]).isEmpty)
        #expect(await service.details(for: ["song"])["song"]?.saved == true)
        #expect(
            server.requests.map { $0.request.url?.path(percentEncoded: false) } == [
                "/jellyfin/allstarr/v1/tracks/facts", "/jellyfin/allstarr/v1/tracks/facts",
            ])
    }

    @Test func invalidationDuringFetchDiscardsStaleFacts() async throws {
        let gate = AllstarrTestGate()
        let server = AllstarrTestServer { request in
            if request.number == 1 { await gate.wait() }
            return .facts(request.ids, saved: request.number > 1)
        }
        let service = server.service()
        let pending = Task { await service.details(for: ["song"]) }
        try await server.waitForRequests(1)
        await service.invalidateDetails(for: ["song"])
        await gate.open()
        #expect(await pending.value["song"]?.saved == true)
        #expect(await service.details(for: ["song"])["song"]?.saved == true)
        #expect(server.requests.count == 2)
    }

    @Test func resyncDropsAllDetails() async throws {
        let server = AllstarrTestServer { .facts($0.ids) }
        let service = server.service()
        _ = await service.details(for: ["one", "two"])
        await service.invalidateAllDetails()
        _ = await service.details(for: ["one", "two"])
        #expect(server.requests.count == 2)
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

    /// The older feature names stand only for what the session's own features announce: on by themselves they ask
    /// nothing, and each feature is unavailable, as on a plain Jellyfin server.
    @Test func olderFeatureNamesAloneNeverRequest() async throws {
        let transport = AllstarrTestTransport { request in
            Issue.record("asked \(request.request.path ?? "")")
            return .json("{}")
        }
        let server = AllstarrTestServer { request in
            Issue.record("asked \(request.request.url?.path(percentEncoded: false) ?? "")")
            return .facts([])
        }
        let olderNames: [AllstarrCapabilities.Feature] = [
            .titleMarkers, .itemDetails, .lyricsRich, .lyricsVersions, .fixesMatch, .follow, .searchStream,
            .searchStreamRanked, .searchStreamRankedLibrary, .playCounts, .playActivity, .dashboardLink,
        ]
        let older = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2,
            features: Dictionary(uniqueKeysWithValues: olderNames.map { ($0.rawValue, true) })
        )
        let service = AllstarrService(
            connection: server.connection, capabilities: older, transport: transport, session: server.session
        )
        let revision = AllstarrLyricsRevision(personal: nil, household: nil)
        #expect(await service.details(for: ["song"]).isEmpty)
        #expect(try await service.providerIcon(id: "source") == nil)
        #expect(try await service.playback(requestId: "request", session: server.session) == nil)
        #expect(try await service.lyrics(itemId: "song", sourceId: "source") == nil)
        #expect(try await service.lyricsSources(itemId: "song") == nil)
        #expect(try await service.lyricsVersionSources(itemId: "song") == nil)
        #expect(try await service.pinLyricsSource(itemId: "song", sourceId: "source", revision: revision) == nil)
        #expect(try await service.clearLyricsSource(itemId: "song", revision: revision) == nil)
        #expect(try await service.match(itemId: "song") == nil)
        #expect(try await service.setMatch(itemId: "song", candidateId: "candidate", revision: "rev") == nil)
        #expect(try await service.rejectMatch(itemId: "song", revision: "rev") == nil)
        #expect(try await service.clearMatch(itemId: "song", revision: "rev") == nil)
        #expect(try await service.report(kind: .other, note: "note") == nil)
        #expect(try await service.mixes().isEmpty)
        #expect(try await service.mixItems(mixId: "mix").isEmpty)
        #expect(await service.mixCoverURL(mixId: "mix") == nil)
        let releases = try await service.releases()
        #expect(releases.releases.isEmpty && releases.followedArtists.isEmpty)
        #expect(try await service.follow(artistId: "artist") == nil)
        #expect(try await service.unfollow(artistId: "artist") == nil)
        #expect(try await service.searchLyrics("words").isEmpty)
        #expect(try await service.appearances(of: "album").isEmpty)
        #expect(try await service.similarAlbums(to: "album").isEmpty)
        #expect(try await service.karaokeModel(session: server.session) == nil)
        #expect(await transport.requests.isEmpty)
        #expect(server.requests.isEmpty)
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
        let plain = AllstarrService(
            connection: connection, capabilities: allstarrTestCapabilities, transport: transport)
        #expect(try await plain.match(itemId: "song") == nil)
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
                return .json(
                    #"""
                    {"state":"matched","confidence":0.71,"authority":"automatic",
                     "current":{"candidateId":"current","title":"Live version","artist":"Artist","album":null,
                                "durationMs":null,"isrc":null,"provider":{"id":"orbit","name":"Orbit","iconUrl":null},
                                "isExternal":true,"confidence":0.71,"reasons":[]},
                     "candidates":[],"revision":"current-revision"}
                    """#)
            }
            #expect(request.operationID == "rejectItemMatch")
            #expect(request.request.method == .post)
            // Every feature is on in these tests, the match among them, so the call goes to its current route.
            #expect(request.request.path == "/allstarr/v1/tracks/song/match/reject")
            let body = try JSONDecoder().decode([String: String].self, from: request.body)
            #expect(body == ["expectedRevision": "current-revision"])
            return .json(
                #"{"state":"unmatched","confidence":null,"authority":"personal","current":null,"candidates":[],"revision":"rejected-revision"}"#
            )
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
        let missing = service(
            AllstarrTestTransport { _ in
                .json(#"{"code":"not_found","error":"Unknown occurrence."}"#, status: .notFound)
            })
        #expect(try await missing.match(itemId: "song") == nil)
        let unavailable = service(
            AllstarrTestTransport { _ in
                .json(#"{"code":"unavailable","error":"Try later."}"#, status: .serviceUnavailable)
            })
        await #expect(throws: AllstarrServiceError.unavailable) { try await unavailable.match(itemId: "song") }
        let forbidden = service(
            AllstarrTestTransport { _ in
                .json(#"{"code":"forbidden","error":"Listener token required."}"#, status: .forbidden)
            })
        await #expect(
            throws: AllstarrServiceError.server(statusCode: 403, code: "forbidden", message: "Listener token required.")
        ) {
            try await forbidden.match(itemId: "song")
        }
    }

    @Test func lyricsRevisionRoundTripsBothLayersAsNumbers() async throws {
        let transport = AllstarrTestTransport { request in
            if request.operationID == "getLyricsSources" {
                return .json(
                    #"{"sources":[{"sourceId":"local","format":null,"preview":null}],"chosen":null,"revision":{"personal":{"id":"p","revision":7},"household":{"id":"h","revision":12}}}"#
                )
            }
            let body = try JSONDecoder().decode(LyricsWrite.self, from: request.body)
            #expect(body.sourceId == "local")
            #expect(body.expectedRevision.personal == .init(id: "p", revision: 7))
            #expect(body.expectedRevision.household == .init(id: "h", revision: 12))
            return .json(
                #"{"chosen":{"sourceId":"local","layer":"personal"},"revision":{"personal":{"id":"p","revision":8},"household":{"id":"h","revision":12}}}"#
            )
        }
        let service = service(transport)
        let review = try #require(try await service.lyricsSources(itemId: "song"))
        #expect(review.sources.first?.format == nil && review.sources.first?.preview == nil)
        let saved = try await service.pinLyricsSource(itemId: "song", sourceId: "local", revision: review.revision)
        #expect(saved?.revision.personal?.revision == 8)
        #expect(saved?.chosen?.layer == "personal")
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
        let first = AllstarrService(
            connection: allstarrTestConnection, capabilities: allstarrTestCapabilities, transport: transport,
            iconCacheDirectory: directory)
        #expect(try await first.providerIcon(id: "source") == bytes)
        let next = AllstarrService(
            connection: allstarrTestConnection, capabilities: allstarrTestCapabilities, transport: transport,
            iconCacheDirectory: directory)
        #expect(try await next.providerIcon(id: "source") == bytes)
        #expect(await transport.requests.count == 2)
    }

    @Test func providerURLsAreAbsoluteAndPreserveTheServerMount() async throws {
        let server = AllstarrTestServer { _ in
            .init(
                body:
                    #"{"tracks":[{"id":"trk_song","aliases":["song"],"isExternal":true,"provider":{"id":"source","name":"Source","iconUrl":"/allstarr/v1/providers/source/icon","glyphUrl":null},"format":{"codec":"flac","bitDepth":24,"sampleRate":96000,"bitrate":2304000},"explicit":null,"saved":false,"keep":{"state":"inProgress","progress":0.4},"match":{"state":"matched","confidence":0.9,"authority":"personal"},"lyrics":{"available":true,"format":"word","source":"local"}}],"missing":[]}"#
            )
        }
        let value = try #require(await server.service().details(for: ["song"])["song"])
        #expect(
            value.provider?.iconURL?.absoluteString == server.connection.baseURL.absoluteString
                + "/allstarr/v1/providers/source/icon")
        #expect(value.audio?.sampleRate == 96_000 && value.audio?.bitDepth == 24 && value.audio?.bitrate == 2_304_000)
        #expect(value.explicit == nil && value.isExternal)
        #expect(value.keep.state == .inProgress && value.keep.progress == 0.4)
        #expect(value.match?.authority == "personal" && value.lyrics.format == .word)
    }

    /// A picture the server names for an artist resolves on this server: its routes said "v2" before its first API
    /// was retired and say "v1" now, so both read alike.
    @Test(arguments: [
        "/allstarr/v1/artists/service-artist/image",
        "https://music.example/jellyfin/allstarr/v1/artists/service-artist/image",
        "/allstarr/v1/artists/service-artist/image",
    ])
    func artistPicturesResolveAsAllstarrResources(path: String) {
        let version = path.contains("/v2/") ? "v2" : "v1"
        #expect(
            allstarrTestConnection.allstarrArtistImageURL(path)
                == URL(string: "https://music.example/jellyfin/allstarr/\(version)/artists/service-artist/image"))
    }

    @Test(arguments: [nil, "", "https://elsewhere.example/image.jpg"] as [String?])
    func missingOrOffServerArtistPicturesStayAbsent(path: String?) {
        #expect(allstarrTestConnection.allstarrArtistImageURL(path) == nil)
    }

    @Test func oldReleaseArtistSnapshotsStillRestoreFollowsAndReleases() throws {
        let follows = try JSONDecoder().decode(
            [CachedReleaseArtist].self,
            from: Data(#"[{"artistId":"abc","name":"The Tidelines"},{"name":"Low Hum"}]"#.utf8)
        )
        let artists = [AllstarrReleaseArtist](snapshot: follows)
        #expect(
            artists == [
                AllstarrReleaseArtist(artistId: "abc", name: "The Tidelines"),
                AllstarrReleaseArtist(artistId: nil, name: "Low Hum"),
            ])
        #expect(artists.allSatisfy { $0.imageURL == nil })

        let release = try JSONDecoder().decode(
            CachedRelease.self,
            from: Data(
                #"""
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
            imageURL: URL(
                string: "https://music.example/jellyfin/Items/abc/Images/Primary?fillWidth=600&quality=90&tag=t1")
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

    private func service(
        _ transport: AllstarrTestTransport, capabilities: AllstarrCapabilities? = allstarrTestCapabilities
    ) -> AllstarrService {
        AllstarrService(connection: allstarrTestConnection, capabilities: capabilities, transport: transport)
    }
}

extension AllstarrEventParser {
    fileprivate mutating func frames(for text: String) -> [Output] {
        var frames: [Output] = []
        for byte in Data(text.utf8) { frames += self.frames(byte) }
        return frames
    }
}

struct AllstarrEventParserTests {
    @Test func chunkBoundariesCommentsAndMultilineData() {
        let text =
            "\u{feff}: ping\r\nevent: ready\r\ndata: {}\r\n\r\n"
            + "event: keep.updated\ndata: {\"itemId\":\"café🎵\",\ndata: \"state\":\"inProgress\",\"progress\":0.5}\n\n"
            + ": ping\n\nevent: match.updated\ndata: {\"itemId\":\"song\",\"state\":\"matched\"}\n\n"
        let bytes = Data(text.utf8)
        for chunkSize in [1, 2, 7, bytes.count] {
            var parser = AllstarrEventParser()
            var events: [AllstarrEvent] = []
            for start in stride(from: 0, to: bytes.count, by: chunkSize) {
                events += parser.append(bytes.subdata(in: start..<min(start + chunkSize, bytes.count)))
            }
            #expect(
                events == [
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
        #expect(
            parser.append(Data(text.utf8)) == [
                .resync,
                .lyricsUpdated(
                    itemId: "song", revision: .init(personal: .init(id: "pin", revision: 2), household: nil)),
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
        #expect(
            parser.append(Data(text.utf8)) == [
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
        #expect(
            parser.append(Data(text.utf8)) == [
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
        #expect(
            outputs == [
                .event(.trackLoudnessUpdated(itemId: "trk_1", trackGain: -9.4)),
                .event(.trackLoudnessUpdated(itemId: "ext-deezer-song-1", trackGain: -9.4)),
            ])
    }

    /// The event stream: a song comes with every id it answers to, frames carry ids, and "ready" and "resync" are
    /// different things.
    @Test func eventsReachTheSongByEveryIdItIsKnownBy() {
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
        #expect(
            frames == [
                .event(.keepUpdated(itemId: "trk_1", state: .inProgress, progress: 0.25)),
                .event(.keepUpdated(itemId: "ext-deezer-song-1", state: .inProgress, progress: 0.25)),
                .event(.keepUpdated(itemId: "library-1", state: .inProgress, progress: 0.25)),
                .event(.matchUpdated(itemId: "trk_1", state: "matched")),
                .event(.matchUpdated(itemId: "ext-deezer-song-1", state: "matched")),
                .event(.lyricsUpdated(itemId: "trk_2", revision: .init(personal: nil, household: nil))),
                .event(.playbackUpdated(itemId: "trk_1")), .event(.playbackUpdated(itemId: "ext-deezer-song-1")),
                // The playlist page opens by the media server's id, not allstarr's own.
                .event(.mixUpdated(mixId: "mix_c5c69af052e24d07a5d39c1c1d6f0f11", playlistId: "jellyfin-playlist")),
                .event(
                    .libraryAdditionUpdated(
                        id: "add-1", itemId: "ext-deezer-song-1", state: .added, libraryItemId: "library-1", reason: "")
                ),
                .event(.libraryRequestUpdated(id: "req-1", itemId: "ext-deezer-album-2", state: .requested)),
                .event(.preferencesUpdated(field: "libraries")),
                .ready,
            ])
        // The cursor is the last frame's id, whether or not its event was one this build reads.
        #expect(parser.lastEventID == "50")

        #expect(parser.frames(for: "id: 51\nevent: resync\ndata: {}\n\n") == [.resync])
        #expect(parser.lastEventID == "51")
    }

    @Test func anAddWaitingItsTurnSaysUntilWhen() throws {
        var parser = AllstarrEventParser()
        let text = """
            event: libraryAddition.updated
            data: {"row":{"id":"add-1","itemId":"trk_1","unit":"song","state":"adding","title":"Glown Up","step":"fetching","stepsDone":0,"stepsTotal":8,"waitingUntil":"2026-12-08T10:40:00Z"}}


            """
        let events = parser.append(Data(text.utf8))
        guard case .libraryAdditionUpdated(_, _, _, _, _, _, let steps)? = events.first else {
            Issue.record("Expected a library add, got \(events)")
            return
        }
        #expect(steps?.step == .fetching)
        #expect(steps?.waitingUntil == Date(timeIntervalSince1970: 1_796_726_400))
    }

    @Test func aMixIsTheSameMixInEitherSpelling() {
        #expect(
            AllstarrMixID.spellings(of: "mix_c5c69af052e24d07a5d39c1c1d6f0f11")
                == ["mix_c5c69af052e24d07a5d39c1c1d6f0f11", "c5c69af0-52e2-4d07-a5d3-9c1c1d6f0f11"])
        #expect(
            AllstarrMixID.spellings(of: "C5C69AF0-52E2-4D07-A5D3-9C1C1D6F0F11")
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
        let ignored =
            "event: unknown\ndata: {}\n\nevent: keep.updated\ndata: invalid\n\n"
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
        let oversized =
            "event: keep.updated\ndata: " + String(repeating: "x", count: 256 * 1024)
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

// Every feature but those whose readers send their own requests: these tests answer through the generated client's
// transport (AllstarrTestServer, AllstarrMixesTests and AllstarrDiscoveryTests cover the others).
private let allstarrTestCapabilities = AllstarrCapabilities(
    serverVersion: "1", apiVersion: 1,
    features: Dictionary(
        uniqueKeysWithValues: AllstarrCapabilities.Feature.allCases
            .filter { !allstarrOwnReaderFeatures.contains($0) }.map { ($0.rawValue, true) })
)

private struct LyricsWrite: Decodable {
    let sourceId: String
    let expectedRevision: AllstarrLyricsRevision
}

extension AllstarrTestServer {
    fileprivate var connection: JellyfinConnection {
        JellyfinConnection(
            baseURL: address.appending(path: "jellyfin"), authorization: allstarrTestConnection.authorization,
            deviceId: allstarrTestConnection.deviceId, userId: allstarrTestConnection.userId, isAllstarr: true
        )
    }

    fileprivate func service() -> AllstarrService {
        AllstarrService(
            connection: connection,
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2, features: ["tracksFacts": true]
            ),
            transport: AllstarrTestTransport { request in
                Issue.record("asked the generated client for \(request.operationID)")
                return .json("{}")
            },
            session: session
        )
    }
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

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let data = if let body { try await Data(collecting: body, upTo: 1_000_000) } else { Data() }
        let recorded = RecordedRequest(
            request: request, body: data, baseURL: baseURL, operationID: operationID, number: requests.count + 1)
        requests.append(recorded)
        let result = try await reply(recorded)
        var response = HTTPResponse(status: result.status)
        response.headerFields[.contentType] = result.contentType
        response.headerFields[.eTag] = result.etag
        return (response, result.data.map { HTTPBody($0) })
    }

    func waitForRequests(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: TestPatience.wait)
        while requests.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(requests.count >= count)
    }
}
