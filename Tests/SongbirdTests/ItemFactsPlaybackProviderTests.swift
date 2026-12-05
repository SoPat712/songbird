import SongbirdModels
import Foundation
import GRDB
import HTTPTypes
import Observation
import OpenAPIRuntime
import Synchronization
@testable import Persistence
@testable import ServerKit
import Testing

@MainActor
struct ItemFactsPlaybackProviderTests {
    @Test(arguments: [false, true])
    func playbackCorrectsCachedAndPersistedProviderBeforeRefreshing(hasCatalogProvider: Bool) async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        let refreshGate = PlaybackProviderGate()
        defer { Task { await refreshGate.open() } }
        let catalog = hasCatalogProvider ? "catalog" : nil
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number > 1 { await refreshGate.wait() }
            return try detailsResponse(request.ids, provider: catalog, explicit: request.number == 1)
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.request(["song"])
        try await waitForState { store.facts(for: "song") != nil }
        var expected = try #require(store.facts(for: "song"))
        expected.provider = provider("serving")

        store.setCurrentItem("song")
        await transport.wait(for: .detailsCount, count: 2)

        #expect(store.facts(for: "song") == expected)
        let rowSource = store.source(for: store.facts(for: "song"))
        let playerSource = store.source(for: store.facts(for: "song"), playback: store.playback(for: "song"))
        #expect(rowSource.provider == provider("serving"))
        #expect(playerSource.provider == rowSource.provider)
        await store.finishPersistence()
        let persistedProvider = try await database.itemFacts(accountId: account.id).first?.provider
        #expect(persistedProvider == provider("serving"))

        await refreshGate.open()
        try await waitForState { store.facts(for: "song")?.explicit == false }
        #expect(store.facts(for: "song")?.provider == provider("serving"))
        await store.finishPersistence()
        let persistedFacts = try await database.itemFacts(accountId: account.id).first
        #expect(persistedFacts?.provider == provider("serving") && persistedFacts?.explicit == false)
    }

    @Test func aSongTheServerKnowsByAnotherIdGetsItsPlaybackFromTheStreamsRequest() async throws {
        let transport = PlaybackProviderTransport { request in
            switch request.operationID {
            case "getCurrentPlayback": return playbackResponse(itemId: "ext-other-spelling", provider: "serving")
            case "getPlayback": return playbackResponse(itemId: "ext-other-spelling", provider: "serving", delivered: true)
            default: return try detailsResponse(request.ids, provider: "serving")
            }
        }
        let store = ItemFactsStore(service: service(transport))
        store.streamRequestID = { $0 == "song" ? "0f8fad5b-d9cb-469f-a165-70867728950e" : nil }
        store.setCurrentItem("song")
        await store.playbackCompletion?.value

        let playback = try #require(store.playback(for: "song"))
        #expect(playback.provider == provider("serving"))
        #expect(playback.delivered?.codec == "mp3" && playback.delivered?.bitrate == 128_000)

        // Without a stream request the other id's playback isn't taken for this song.
        store.streamRequestID = { _ in nil }
        store.setCurrentItem("second")
        await transport.wait(for: .completedPlaybackCount, count: 3)
        for _ in 0..<8 { await Task.yield() }
        #expect(store.playback(for: "second") == nil)
        store.setCurrentItem(nil)
    }

    @Test func aPlaybackWithoutItsFormatGetsItOnceTheStreamAnswers() async throws {
        // The current playback names the song, but says what is delivered only while the stream is open.
        let transport = PlaybackProviderTransport { request in
            switch request.operationID {
            case "getCurrentPlayback": return playbackResponse(itemId: "song", provider: "serving")
            case "getPlayback": return playbackResponse(itemId: "another-id", provider: "serving", delivered: true)
            default: return try detailsResponse(request.ids, provider: "serving")
            }
        }
        let store = ItemFactsStore(service: service(transport))
        var hasAnswered = false
        store.streamRequestID = { _ in hasAnswered ? "0f8fad5b-d9cb-469f-a165-70867728950e" : nil }
        store.setCurrentItem("song")
        await store.playbackCompletion?.value
        #expect(store.playback(for: "song") != nil && store.playback(for: "song")?.delivered == nil)

        // Another song's stream changes nothing; this song's brings the format.
        hasAnswered = true
        store.streamAnswered(for: "other")
        #expect(store.playbackCompletion == nil)
        store.streamAnswered(for: "song")
        await store.playbackCompletion?.value
        #expect(store.playback(for: "song")?.delivered?.bitrate == 128_000)
        let asked = await transport.playbackCount
        #expect(asked == 3)

        // Once the format is known a later range request's answer asks nothing more.
        store.streamAnswered(for: "song")
        #expect(store.playbackCompletion == nil)
        #expect(await transport.playbackCount == 3)
    }

    /// A server that answers by a stream's request id is asked only that: v1's current playback is never read, and
    /// a song whose stream hasn't answered yet has no playback until it does.
    @Test func aServerThatAnswersByTheStreamsRequestIsNeverAskedForTheCurrentPlayback() async throws {
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" || request.operationID == "getPlayback" {
                Issue.record("asked v1 for \(request.operationID)")
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let asked = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            asked.withLock { $0.append(url.path(percentEncoded: false)) }
            let body = #"""
            {"playbackId":"0f8fad5bd9cb469fa16570867728950e",
             "delivered":{"container":"flac","codec":"flac","bitrate":900000,"sampleRate":44100,"bitDepth":16,"isLossless":true},
             "serving":null,"provider":{"id":"serving","name":"Serving","iconUrl":null,"glyphUrl":null},
             "cached":false,"routeReason":"playback-start","trackId":"trk_other_spelling","startedAt":"2026-11-19T11:00:00Z"}
            """#
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            ))
            return (response, Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(
            connection: JellyfinConnection(
                baseURL: server.address, authorization: "test-token", deviceId: "facts-device", userId: "listener",
                isAllstarr: true
            ),
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2,
                features: ["itemDetails": true, "playback": true, "v2PlaybackRequestStatus": true]
            ),
            transport: transport
        )
        let store = ItemFactsStore(service: service)
        store.playbackSession = server.session
        var hasAnswered = false
        store.streamRequestID = { _ in hasAnswered ? "0f8fad5b-d9cb-469f-a165-70867728950e" : nil }

        store.setCurrentItem("song")
        for _ in 0..<8 { await Task.yield() }
        #expect(store.playback(for: "song") == nil && asked.withLock { $0.isEmpty })

        hasAnswered = true
        store.streamAnswered(for: "song")
        await store.playbackCompletion?.value
        let playback = try #require(store.playback(for: "song"))
        #expect(playback.delivered == AllstarrAudioFacts(codec: "flac", bitDepth: 16, sampleRate: 44_100, bitrate: 900_000))
        #expect(playback.provider?.id == "serving" && playback.itemId == "song")
        #expect(asked.withLock { $0 } == ["/allstarr/v2/playback/0f8fad5bd9cb469fa16570867728950e"])
        store.setCurrentItem(nil)
    }

    /// v2 reads a playback by the 32 hex characters the stream's answer carried; the hyphenated form gets a 400.
    @Test func thePlaybackIsAskedForByTheIdAsTheStreamGaveIt() {
        #expect(AllstarrService.playbackStatusPath(requestId: "01a1f433-283f-7267-a952-d0750b97e390")
            == ["allstarr", "v2", "playback", "01a1f433283f7267a952d0750b97e390"])
        #expect(AllstarrService.playbackStatusPath(requestId: "01A1F433283F7267A952D0750B97E390").last
            == "01a1f433283f7267a952d0750b97e390")
    }

    @Test func aPlaybackReadByItsRequestIdCarriesWhatWasDelivered() throws {
        let body = #"""
        {"playbackId":"0f8fad5bd9cb469fa16570867728950e",
         "delivered":{"container":"mp3","codec":"mp3","bitrate":128000,"sampleRate":44100,"bitDepth":null,"isLossless":false},
         "serving":null,
         "provider":{"id":"spotiflac-deezer","name":"Deezer","iconUrl":"/providers/deezer/icon","glyphUrl":null},
         "cached":true,"routeReason":"playback-start","trackId":"trk_1","startedAt":"2026-11-17T13:46:00Z"}
        """#
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example")!, authorization: "test-token",
            deviceId: "facts-device", userId: "listener", isAllstarr: true
        )
        let facts = try PlaybackFacts(status: Data(body.utf8), connection: connection)
        #expect(facts.delivered == AllstarrAudioFacts(codec: "mp3", bitDepth: nil, sampleRate: 44_100, bitrate: 128_000))
        #expect(facts.provider?.name == "Deezer" && facts.cached && facts.itemId == "trk_1")
        // A playback the server holds no format for still decodes.
        let bare = try PlaybackFacts(status: Data(#"{"playbackId":"x","delivered":null,"provider":null}"#.utf8), connection: connection)
        #expect(bare.delivered == nil && bare.provider == nil && !bare.cached)
    }

    @Test func playbackCorrectsRestoredRowsAndTheCorrectionSurvivesReopening() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let detailsGate = PlaybackProviderGate()
        defer { Task { await detailsGate.open() } }
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            await detailsGate.wait()
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        try await waitForState { store.facts(for: "song") != nil }

        store.setCurrentItem("song")
        try await waitForState { store.facts(for: "song")?.provider == provider("serving") }

        #expect(store.facts(for: "song")?.explicit == true)
        #expect(store.source(for: store.facts(for: "song")).provider == store.playback(for: "song")?.provider)
        await store.finishPersistence()
        let persistedProvider = try await database.itemFacts(accountId: account.id).first?.provider
        #expect(persistedProvider == provider("serving"))
        let reopened = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        try await waitForState { reopened.facts(for: "song")?.provider == provider("serving") }
        #expect(reopened.facts(for: "song")?.explicit == true)
        #expect(reopened.playback(for: "song") == nil)
    }

    @Test func playbackArrivingBeforeRestorationAndDetailsReconcilesBoth() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let releaseRead = DispatchSemaphore(value: 0)
        let readStarted = AsyncStream<Void>.makeStream()
        let blockedRead = Task.detached {
            try await database.writer.read { _ in
                readStarted.continuation.yield(())
                releaseRead.wait()
            }
        }
        defer { releaseRead.signal() }
        var readStarts = readStarted.stream.makeAsyncIterator()
        await readStarts.next()
        readStarted.continuation.finish()
        let detailsGate = PlaybackProviderGate()
        defer { Task { await detailsGate.open() } }
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            await detailsGate.wait()
            return try detailsResponse(request.ids, provider: "catalog", explicit: false)
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.setCurrentItem("song")
        try await waitForState { store.playback(for: "song")?.provider == provider("serving") }
        #expect(store.facts(for: "song") == nil)

        releaseRead.signal()
        try await blockedRead.value
        try await waitForState { store.facts(for: "song")?.provider == provider("serving") }
        #expect(store.facts(for: "song")?.explicit == true)
        await store.finishPersistence()
        let persistedProvider = try await database.itemFacts(accountId: account.id).first?.provider
        #expect(persistedProvider == provider("serving"))

        await detailsGate.open()
        try await waitForState { store.facts(for: "song")?.explicit == false }
        #expect(store.facts(for: "song")?.provider == provider("serving"))
        #expect(await transport.detailsCount <= 2)
    }

    @Test func playbackBeforeInitialDetailsRequestsOneCorrectiveRefresh() async throws {
        let detailsGate = PlaybackProviderGate()
        defer { Task { await detailsGate.open() } }
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number == 1 { await detailsGate.wait() }
            return try detailsResponse(request.ids, provider: "catalog", explicit: request.number == 1)
        }
        let store = ItemFactsStore(service: service(transport))
        store.setCurrentItem("song")
        try await waitForState { store.playback(for: "song")?.provider == provider("serving") }
        #expect(store.facts(for: "song") == nil)

        await detailsGate.open()
        try await waitForState { store.facts(for: "song")?.explicit == false }
        await store.playbackCompletion?.value
        await store.finishDetails()

        #expect(store.facts(for: "song")?.provider == provider("serving"))
        #expect(await transport.detailsCount == 2)
    }

    @Test func unchangedPlaybackProviderDoesNotRefreshDetails() async throws {
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: "song", provider: "catalog")
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.request(["song"])
        try await waitForState { store.facts(for: "song") != nil }
        store.setCurrentItem("song")
        try await waitForState { store.playback(for: "song") != nil }
        await store.playbackCompletion?.value
        await store.finishDetails()

        #expect(store.facts(for: "song")?.provider == provider("catalog"))
        #expect(await transport.detailsCount == 1)
    }

    @Test func correctiveRefreshKeepsTheProviderAfterPlaybackMovesOn() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        let refreshGate = PlaybackProviderGate()
        defer { Task { await refreshGate.open() } }
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number > 1 { await refreshGate.wait() }
            return try detailsResponse(request.ids, provider: "catalog", explicit: request.number == 1)
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.request(["song"])
        try await waitForState { store.facts(for: "song") != nil }
        store.setCurrentItem("song")
        await transport.wait(for: .detailsCount, count: 2)
        #expect(store.facts(for: "song")?.provider == provider("serving"))

        store.setCurrentItem(nil)
        await refreshGate.open()
        try await waitForState { store.facts(for: "song")?.explicit == false }

        #expect(store.playback(for: "song") == nil)
        #expect(store.source(for: store.facts(for: "song")).provider == provider("serving"))
        await store.finishPersistence()
        let persistedFacts = try await database.itemFacts(accountId: account.id).first
        #expect(persistedFacts?.provider == provider("serving") && persistedFacts?.explicit == false)
    }

    @Test func playbackCorrectionRejectsDetailsAlreadyInFlight() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        let oldDetailsGate = PlaybackProviderGate()
        defer { Task { await oldDetailsGate.open() } }
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number == 2 { await oldDetailsGate.wait() }
            return try detailsResponse(request.ids, provider: "catalog", explicit: request.number < 3)
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.request(["song"])
        try await waitForState { store.facts(for: "song") != nil }
        await store.refresh(["song"])
        await transport.wait(for: .detailsCount, count: 2)

        store.setCurrentItem("song")
        try await waitForState { store.facts(for: "song")?.provider == provider("serving") }
        await store.finishPersistence()
        let persistedProvider = try await database.itemFacts(accountId: account.id).first?.provider
        #expect(persistedProvider == provider("serving"))
        await oldDetailsGate.open()
        try await waitForState { store.facts(for: "song")?.explicit == false }

        #expect(await transport.detailsCount == 3)
        #expect(store.facts(for: "song")?.provider == provider("serving"))
        await store.finishPersistence()
        let refreshedProvider = try await database.itemFacts(accountId: account.id).first?.provider
        #expect(refreshedProvider == provider("serving"))
    }

    @Test func failedCorrectiveRefreshRetainsTheReconciledFacts() async throws {
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number > 1 { throw URLError(.timedOut) }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.request(["song"])
        try await waitForState { store.facts(for: "song") != nil }
        store.setCurrentItem("song")
        await transport.wait(for: .completedDetailsCount, count: 2)
        await store.playbackCompletion?.value
        await store.finishDetails()
        store.setCurrentItem(nil)

        #expect(store.facts(for: "song")?.provider == provider("serving"))
        #expect(store.facts(for: "song")?.explicit == true)
    }

    @Test(arguments: [false, true])
    func providerlessOrUnrelatedPlaybackDoesNotRewriteFacts(unrelated: Bool) async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                return playbackResponse(itemId: unrelated ? "other" : "song", provider: unrelated ? "serving" : nil)
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.request(["song", "other"])
        try await waitForState { store.facts(for: "song") != nil && store.facts(for: "other") != nil }
        store.setCurrentItem("song")
        if unrelated {
            await transport.wait(for: .completedPlaybackCount, count: 3)
            #expect(store.playback(for: "song") == nil)
        } else {
            try await waitForState { store.playback(for: "song") != nil }
            #expect(store.playback(for: "song")?.provider == nil)
        }
        await store.playbackCompletion?.value
        await store.finishDetails()

        #expect(store.facts(for: "song")?.provider == provider("catalog"))
        #expect(store.facts(for: "other")?.provider == provider("catalog"))
        #expect(store.playback(for: "other") == nil)
        #expect(await transport.detailsCount == 1)
        await store.finishPersistence()
        let persisted = try await database.itemFacts(accountId: account.id)
        #expect(persisted.count == 2)
        #expect(persisted.allSatisfy { $0.provider == provider("catalog") })
    }

    @Test func oldAccountPlaybackCannotReconcileReplacementFacts() async throws {
        let database = try AppDatabase.makeInMemory()
        let first = try await insertAccount(in: database, user: "first")
        let second = try await insertAccount(in: database, user: "second")
        try await database.saveItemFacts([cachedFacts()], accountId: first.id)
        try await database.saveItemFacts([cachedFacts()], accountId: second.id)
        let playbackGate = PlaybackProviderGate()
        defer { Task { await playbackGate.open() } }
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                await playbackGate.wait()
                return playbackResponse(itemId: "song", provider: "serving")
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: first.id)
        try await waitForState { store.facts(for: "song") != nil }
        store.setCurrentItem("song")
        await transport.wait(for: .playbackCount, count: 1)
        let oldPlayback = store.playbackCompletion

        store.use(accountId: second.id, connection: nil, capabilities: nil)
        await playbackGate.open()
        await transport.wait(for: .completedPlaybackCount, count: 1)
        await oldPlayback?.value
        let firstRows = try await database.itemFacts(accountId: first.id)
        let secondRows = try await database.itemFacts(accountId: second.id)

        #expect(store.facts(for: "song") == nil)
        #expect(store.playback(for: "song") == nil)
        #expect(firstRows.first?.provider == provider("catalog"))
        #expect(secondRows.first?.provider == provider("catalog"))
    }

    @Test func oldItemPlaybackCannotReconcileTheCurrentOrPreviousSong() async throws {
        let playbackGate = PlaybackProviderGate()
        defer { Task { await playbackGate.open() } }
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "getCurrentPlayback" {
                if request.number == 1 {
                    await playbackGate.wait()
                    return playbackResponse(itemId: "song", provider: "serving")
                }
                return playbackResponse(itemId: "other", provider: "catalog")
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.request(["song", "other"])
        try await waitForState { store.facts(for: "song") != nil && store.facts(for: "other") != nil }
        store.setCurrentItem("song")
        await transport.wait(for: .playbackCount, count: 1)
        let oldPlayback = store.playbackCompletion
        store.setCurrentItem("other")
        try await waitForState { store.playback(for: "other") != nil }
        await playbackGate.open()
        await transport.wait(for: .completedPlaybackCount, count: 2)
        await oldPlayback?.value
        await store.playbackCompletion?.value
        await store.finishDetails()

        #expect(store.playback(for: "song") == nil)
        #expect(store.playback(for: "other")?.provider == provider("catalog"))
        #expect(store.facts(for: "song")?.provider == provider("catalog"))
        #expect(store.facts(for: "other")?.provider == provider("catalog"))
        #expect(await transport.detailsCount == 1)
    }

    private func waitForState(_ condition: @MainActor () -> Bool) async throws {
        while true {
            try Task.checkCancellation()
            let changes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let satisfied = withObservationTracking {
                condition()
            } onChange: {
                changes.continuation.yield(())
            }
            if satisfied {
                changes.continuation.finish()
                return
            }
            var iterator = changes.stream.makeAsyncIterator()
            await iterator.next()
            changes.continuation.finish()
        }
    }
}

private func service(_ transport: PlaybackProviderTransport) -> AllstarrService {
    AllstarrService(
        connection: JellyfinConnection(
            baseURL: URL(string: "https://music.example")!, authorization: "test-token",
            deviceId: "facts-device", userId: "listener", isAllstarr: true
        ),
        capabilities: AllstarrCapabilities(
            serverVersion: "1", apiVersion: 1, features: ["itemDetails": true, "playback": true]
        ),
        transport: transport
    )
}

private func insertAccount(in database: AppDatabase, user: String = "listener") async throws -> Account {
    let value = Account(
        serverId: "server", serverName: "Music", userId: user, userName: user,
        addresses: [URL(string: "https://music.example")!], isAllstarr: true
    )
    try await database.writer.write { db in try value.insert(db) }
    return value
}

private func provider(_ id: String) -> AllstarrProvider {
    AllstarrProvider(
        id: id, name: id,
        iconURL: URL(string: "https://music.example/providers/\(id)/icon"),
        glyphURL: URL(string: "https://music.example/providers/\(id)/glyph")
    )
}

private func cachedFacts() -> ItemFacts {
    ItemFacts(
        id: "song", isExternal: true, canonicalRecordingId: nil, isrc: nil,
        provider: provider("catalog"), audio: nil, explicit: true, saved: false,
        keep: .init(state: .none, progress: nil), match: nil,
        lyrics: .init(available: false, format: nil, source: nil)
    )
}

private func providerResponse(_ id: String?) -> String {
    guard let id else { return "null" }
    return #"{"id":"\#(id)","name":"\#(id)","iconUrl":"/providers/\#(id)/icon","glyphUrl":"/providers/\#(id)/glyph"}"#
}

private func detailsResponse(_ ids: [String], provider: String?, explicit: Bool = true) throws -> String {
    let items = try ids.map { id in
        let encoded = String(decoding: try JSONEncoder().encode(id), as: UTF8.self)
        return #"""
        {"id":\#(encoded),"isExternal":true,"canonicalRecordingId":"recording","isrc":"USABC2600001",
         "provider":\#(providerResponse(provider)),"audio":{"codec":"flac","bitDepth":24,"sampleRate":96000,"bitrate":2304000},
         "explicit":\#(explicit),"saved":true,"keep":{"state":"kept","progress":1},
         "match":{"state":"matched","confidence":0.99,"authority":"personal"},
         "lyrics":{"available":true,"format":"word","source":"server"}}
        """#
    }
    return #"{"items":[\#(items.joined(separator: ","))],"missing":[]}"#
}

private func playbackResponse(itemId: String, provider: String?, delivered: Bool = false) -> String {
    let audio = delivered ? #"{"codec":"mp3","bitDepth":null,"sampleRate":44100,"bitrate":128000}"# : "null"
    return #"""
    {"provider":\#(providerResponse(provider)),"accountScope":null,"cached":false,"delivered":\#(audio),
     "routeReason":null,"itemId":"\#(itemId)","startedAt":"2026-11-02T23:40:00Z"}
    """#
}

private actor PlaybackProviderTransport: ClientTransport {
    struct Request: Sendable {
        let operationID: String
        let number: Int
        let ids: [String]
    }

    private(set) var detailsCount = 0
    private(set) var completedDetailsCount = 0
    private(set) var playbackCount = 0
    private(set) var completedPlaybackCount = 0
    enum Event: Sendable { case detailsCount, completedDetailsCount, playbackCount, completedPlaybackCount }
    private var waiters: [(Event, Int, CheckedContinuation<Void, Never>)] = []
    private let reply: @Sendable (Request) async throws -> String

    func wait(for event: Event, count: Int) async {
        if value(for: event) < count {
            await withCheckedContinuation { waiters.append((event, count, $0)) }
        }
        let observedCount = value(for: event)
        #expect(observedCount == count)
    }

    private func value(for event: Event) -> Int {
        switch event {
        case .detailsCount: detailsCount
        case .completedDetailsCount: completedDetailsCount
        case .playbackCount: playbackCount
        case .completedPlaybackCount: completedPlaybackCount
        }
    }

    private func notifyWaiters() {
        let pending = waiters
        waiters = []
        for (event, count, continuation) in pending {
            if value(for: event) >= count { continuation.resume() }
            else { waiters.append((event, count, continuation)) }
        }
    }

    init(reply: @escaping @Sendable (Request) async throws -> String) {
        self.reply = reply
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let recorded: Request
        if operationID == "getItemDetails" {
            struct Input: Decodable { let ids: [String] }
            let body = try #require(body)
            let data = try await Data(collecting: body, upTo: 1_000_000)
            detailsCount += 1
            recorded = Request(operationID: operationID, number: detailsCount, ids: try JSONDecoder().decode(Input.self, from: data).ids)
        } else {
            #expect(operationID == "getCurrentPlayback" || operationID == "getPlayback")
            playbackCount += 1
            recorded = Request(operationID: operationID, number: playbackCount, ids: [])
        }
        notifyWaiters()
        defer {
            if operationID == "getItemDetails" { completedDetailsCount += 1 }
            else { completedPlaybackCount += 1 }
            notifyWaiters()
        }
        let result = try await reply(recorded)
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(result.utf8)))
    }
}

private actor PlaybackProviderGate {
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
