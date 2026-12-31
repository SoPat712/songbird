import Foundation
import GRDB
import Observation
import SongbirdModels
import Synchronization
import Testing

@testable import Persistence
@testable import ServerKit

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
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number > 1 { await refreshGate.wait() }
            return try detailsResponse(request.ids, provider: catalog, explicit: request.number == 1)
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.plays(through: transport)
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

    /// A playback is read by its stream's request id, which answers for this playback whatever the server calls the
    /// song; a song whose stream hasn't answered has no request to read it by, and nothing is asked.
    @Test func aSongsPlaybackIsReadByItsStreamsRequestWhateverTheServerCallsIt() async throws {
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(itemId: "trk_other_spelling", provider: "serving", delivered: true)
                : try detailsResponse(request.ids, provider: "serving")
        }
        let store = ItemFactsStore(service: service(transport))
        store.plays(through: transport)
        store.setCurrentItem("song")
        await store.playbackCompletion?.value

        let playback = try #require(store.playback(for: "song"))
        #expect(playback.itemId == "song" && playback.provider == provider("serving"))
        #expect(
            playback.delivered == AllstarrAudioFacts(codec: "mp3", bitDepth: nil, sampleRate: 44_100, bitrate: 128_000))
        #expect(transport.paths.contains("/allstarr/v1/playback/streamsong"))

        store.streamRequestID = { _ in nil }
        store.setCurrentItem("second")
        for _ in 0..<8 { await Task.yield() }
        #expect(store.playback(for: "second") == nil)
        #expect(await transport.playbackCount == 1)
        store.setCurrentItem(nil)
    }

    /// A song whose stream hasn't answered yet has no playback until it does; once what is delivered is known, a
    /// later answer from the same stream asks nothing more.
    @Test func aPlaybackIsReadOnceItsStreamHasAnswered() async throws {
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(itemId: "trk_other_spelling", provider: "serving", delivered: true)
                : try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.playbackSession = transport.server.session
        var hasAnswered = false
        store.streamRequestID = { hasAnswered && $0 == "song" ? streamRequest(for: $0) : nil }

        store.setCurrentItem("song")
        for _ in 0..<8 { await Task.yield() }
        #expect(store.playback(for: "song") == nil)
        #expect(await transport.playbackCount == 0)

        hasAnswered = true
        store.streamAnswered(for: "other")
        store.streamAnswered(for: "song")
        await store.playbackCompletion?.value
        let playback = try #require(store.playback(for: "song"))
        #expect(playback.delivered?.bitrate == 128_000)
        #expect(playback.provider?.id == "serving" && playback.itemId == "song")
        #expect(await transport.playbackCount == 1)

        store.streamAnswered(for: "song")
        #expect(store.playbackCompletion == nil)
        #expect(await transport.playbackCount == 1)
        store.setCurrentItem(nil)
    }

    /// The listener picks another service while the song plays: it is opened anew, and the mark goes over to it.
    @Test func aSongOpenedAnewIsReadByItsNewStream() async throws {
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(
                    itemId: "song", provider: request.number == 1 ? "first" : request.number == 2 ? nil : "picked",
                    delivered: true)
                : try detailsResponse(request.ids, provider: "first")
        }
        let store = ItemFactsStore(service: service(transport))
        store.playbackSession = transport.server.session
        store.playbackWaits = [0, 1, 1, 1]
        var stream = "one"
        store.streamRequestID = { _ in stream }
        store.setCurrentItem("song")
        await store.playbackCompletion?.value
        #expect(store.playback(for: "song")?.provider == provider("first"))
        #expect(store.isSourceOfCurrentStream(for: "song"))

        stream = "two"
        store.streamAnswered(for: "song")
        #expect(store.playback(for: "song")?.provider == provider("first"))
        #expect(!store.isSourceOfCurrentStream(for: "song"))
        await store.playbackCompletion?.value
        #expect(store.playback(for: "song")?.provider == provider("picked"))
        #expect(store.isSourceOfCurrentStream(for: "song"))
        #expect(store.providerHeard(of: "song") == provider("picked"))
        let asked = await transport.playbackCount

        store.streamAnswered(for: "song")
        #expect(store.playbackCompletion == nil)
        #expect(await transport.playbackCount == asked)
        store.setCurrentItem(nil)
    }

    /// A song that plays from its copy on the device has no stream to ask about, a week or a restart later either.
    @Test func aCopyShowsTheServiceItsSoundCameFrom() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(itemId: "song", provider: "serving", delivered: true)
                : try detailsResponse(request.ids, provider: "catalog")
        }
        let first = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        first.plays(through: transport)
        first.setCurrentItem("song")
        await first.playbackCompletion?.value
        await first.finishPersistence()
        #expect(try await database.songOrigins(accountId: account.id) == ["song": provider("serving")])
        try await database.deleteItemFacts(accountId: account.id)

        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.streamRequestID = { _ in nil }
        store.setCurrentItem("song")
        try await waitForState { store.facts(for: "song") != nil && store.currentOrigin != nil }
        let facts = try #require(store.facts(for: "song"))
        #expect(facts.provider == provider("catalog") && store.playback(for: "song") == nil)
        #expect(store.source(for: facts, itemId: "song").provider == provider("serving"))
        #expect(store.isSourceOfCurrentStream(for: "song") && !store.isSourceOfCurrentStream(for: "other"))
        #expect(store.providerHeard(of: "song") == provider("serving") && store.providerHeard(of: "other") == nil)

        // Only the player says where the sound comes from; a list says where the song was found.
        store.setCurrentItem("other")
        #expect(store.source(for: facts, itemId: "song").provider == provider("catalog"))
        store.setCurrentItem("song")
        #expect(store.source(for: facts, itemId: "song").provider == provider("serving"))

        // What sounds now still comes from there; only the next play can come from elsewhere.
        store.forgetOrigin(of: "song")
        #expect(store.source(for: facts, itemId: "song").provider == provider("serving"))
        store.setCurrentItem("other")
        store.setCurrentItem("song")
        #expect(store.source(for: facts, itemId: "song").provider == provider("catalog"))
        await store.finishPersistence()
        #expect(try await database.songOrigins(accountId: account.id).isEmpty)
        store.setCurrentItem(nil)
    }

    /// The listener picks another service right after a launch, while the saved ones are being read.
    @Test func aServiceForgottenDuringTheRestoreStaysForgotten() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        for id in ["song", "other"] {
            try await database.saveSongOrigin(provider("before"), for: id, accountId: account.id)
        }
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
        let transport = PlaybackProviderTransport { try detailsResponse($0.ids, provider: "catalog") }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.streamRequestID = { _ in nil }

        store.forgetOrigin(of: "song")
        releaseRead.signal()
        try await blockedRead.value
        store.setCurrentItem("other")
        try await waitForState { store.currentOrigin != nil }
        store.setCurrentItem("song")
        #expect(store.currentOrigin == nil)
        await store.finishPersistence()
        #expect(try await database.songOrigins(accountId: account.id) == ["other": provider("before")])
        store.setCurrentItem(nil)
    }

    /// The next song is loaded while this one plays, and its service is known before it starts, with one question.
    @Test func aSongLoadedAheadIsReadBeforeItPlays() async throws {
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(itemId: "trk_other_spelling", provider: "serving", delivered: true)
                : try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.playbackSession = transport.server.session
        store.streamRequestID = { $0 == "next" ? streamRequest(for: $0) : nil }
        store.setCurrentItem("song")
        store.streamAnswered(for: "next")
        await store.arrivalsCompletion?.value
        #expect(await transport.playbackCount == 1)
        #expect(store.playback(for: "next") == nil)

        store.setCurrentItem("next")
        #expect(store.playback(for: "next")?.provider == provider("serving"))
        #expect(store.playback(for: "next")?.delivered != nil)
        #expect(store.playbackCompletion == nil)
        #expect(await transport.playbackCount == 1)
        store.setCurrentItem(nil)
    }

    /// A download can end while its song streams, and come from another service. The mark, the quality and the service of
    /// what is heard stay as they are, and the file's are shown once the song plays from it.
    @Test func aDownloadThatEndsWhileItsSongStreamsChangesNothingAboutTheStream() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(
                    itemId: "song", provider: request.number == 1 ? "heard" : "downloaded", delivered: true)
                : try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.plays(through: transport)
        var file: String?
        store.fileRequestID = { _ in file }
        store.setCurrentItem("song")
        await store.playbackCompletion?.value
        let heard = try #require(store.playback(for: "song"))
        #expect(heard.provider == provider("heard"))

        file = "file"
        store.streamAnswered(for: "song")
        await store.arrivalsCompletion?.value
        #expect(transport.paths.contains("/allstarr/v1/playback/file"))
        #expect(store.playbackCompletion == nil)
        #expect(store.playback(for: "song") == heard)
        #expect(store.currentOrigin == provider("heard"))
        await store.finishPersistence()
        #expect(try await database.songOrigins(accountId: account.id) == ["song": provider("downloaded")])

        let asked = await transport.playbackCount
        store.setCurrentItem("song")
        #expect(store.playback(for: "song")?.provider == provider("downloaded"))
        #expect(store.currentOrigin == provider("downloaded"))
        #expect(await transport.playbackCount == asked)
        store.setCurrentItem(nil)
    }

    /// A download through a signed link has no request to ask about: the server names its service with the link. The
    /// stream from before it says nothing about a play from the file.
    @Test func aFileThatCameWithItsServiceIsNotAskedAbout() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(itemId: "song", provider: "heard", delivered: true)
                : try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.plays(through: transport)
        store.setCurrentItem("song")
        await store.playbackCompletion?.value
        let asked = await transport.playbackCount

        SongFileOrigin(itemId: "song", accountId: UUID(), provider: provider("another account's")).announce()
        SongFileOrigin(itemId: "song", accountId: account.id, provider: provider("downloaded")).announce()
        #expect(store.currentOrigin == provider("heard"))
        #expect(store.playback(for: "song")?.provider == provider("heard"))

        store.setCurrentItem("song")
        #expect(store.currentOrigin == provider("downloaded"))
        #expect(store.playback(for: "song") == nil)
        for _ in 0..<8 { await Task.yield() }
        #expect(await transport.playbackCount == asked)

        // Streamed again, it is the stream's.
        store.streamRequestID = { _ in "again" }
        store.streamAnswered(for: "song")
        await store.playbackCompletion?.value
        #expect(store.currentOrigin == provider("heard"))
        store.setCurrentItem(nil)
    }

    /// The listener picks another service while the server is asked about the file that came before.
    @Test func anAnswerAboutAFileFromBeforeThePickIsDropped() async throws {
        let gate = PlaybackProviderGate()
        defer { Task { await gate.open() } }
        let transport = PlaybackProviderTransport { request in
            guard request.operationID == "playback" else {
                return try detailsResponse(request.ids, provider: "catalog")
            }
            await gate.wait()
            return playbackResponse(itemId: "next", provider: "before", delivered: true)
        }
        let store = ItemFactsStore(service: service(transport))
        store.playbackSession = transport.server.session
        store.streamRequestID = { $0 == "next" ? streamRequest(for: $0) : nil }
        store.setCurrentItem("song")
        store.streamAnswered(for: "next")
        await transport.wait(for: .playbackCount, count: 1)
        store.forgetOrigin(of: "next")
        await gate.open()
        await store.arrivalsCompletion?.value

        store.streamRequestID = { _ in nil }
        store.setCurrentItem("next")
        #expect(store.currentOrigin == nil && store.playback(for: "next") == nil)
        store.setCurrentItem(nil)
    }

    /// The server writes down which service delivers a stream only after its first bytes; the id to ask by comes before.
    @Test func anAnswerWithoutAServiceIsAskedForAgain() async throws {
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(
                    itemId: "song", provider: request.number > 4 ? "serving" : nil, delivered: request.number > 4)
                : try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.plays(through: transport)
        store.playbackWaits = [0, 1, 1, 1, 1, 1, 1]
        store.setCurrentItem("song")
        await store.playbackCompletion?.value

        let playback = try #require(store.playback(for: "song"))
        #expect(playback.provider == provider("serving") && playback.delivered != nil)
        #expect(await transport.playbackCount == 5)
        store.setCurrentItem(nil)
    }

    /// While the picked service opens, the mark stays on the one that still sounds instead of showing where the song was
    /// found. A new stream whose service the server never names takes it away.
    @Test func theMarkStaysUntilAnotherServiceDelivers() async throws {
        let transport = PlaybackProviderTransport { request in
            request.operationID == "playback"
                ? playbackResponse(
                    itemId: "song", provider: request.number == 1 ? "first" : nil, delivered: request.number != 2)
                : try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.playbackSession = transport.server.session
        store.playbackWaits = [0]
        var stream = "one"
        store.streamRequestID = { _ in stream }
        store.setCurrentItem("song")
        await store.playbackCompletion?.value
        try await waitForState { store.facts(for: "song") != nil }
        let facts = try #require(store.facts(for: "song"))
        func mark() -> AllstarrProvider? {
            store.source(for: facts, playback: store.playback(for: "song"), itemId: "song").provider
        }
        #expect(mark() == provider("first"))

        store.forgetOrigin(of: "song")
        #expect(mark() == provider("first"))
        // Too early: the server hasn't written down where the new stream went.
        store.playbackWaits = [0, 1, 1]
        stream = "two"
        store.streamAnswered(for: "song")
        #expect(mark() == provider("first"))
        await store.playbackCompletion?.value
        #expect(store.playback(for: "song")?.delivered != nil && store.playback(for: "song")?.provider == nil)
        #expect(store.currentOrigin == nil && mark() == nil)
        store.setCurrentItem(nil)
    }

    /// A playback is read by the 32 hex characters the stream's answer carried; the hyphenated form gets a 400.
    @Test func thePlaybackIsAskedForByTheIdAsTheStreamGaveIt() {
        #expect(
            AllstarrService.playbackStatusPath(requestId: "01a1f433-283f-7267-a952-d0750b97e390")
                == ["allstarr", "v1", "playback", "01a1f433283f7267a952d0750b97e390"])
        #expect(
            AllstarrService.playbackStatusPath(requestId: "01A1F433283F7267A952D0750B97E390").last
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
        #expect(
            facts.delivered == AllstarrAudioFacts(codec: "mp3", bitDepth: nil, sampleRate: 44_100, bitrate: 128_000))
        #expect(facts.provider?.name == "Deezer" && facts.cached && facts.itemId == "trk_1")
        // A playback the server holds no format for still decodes.
        let bare = try PlaybackFacts(
            status: Data(#"{"playbackId":"x","delivered":null,"provider":null}"#.utf8), connection: connection)
        #expect(bare.delivered == nil && bare.provider == nil && !bare.cached)
    }

    @Test func playbackCorrectsRestoredRowsAndTheCorrectionSurvivesReopening() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let detailsGate = PlaybackProviderGate()
        defer { Task { await detailsGate.open() } }
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            await detailsGate.wait()
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.plays(through: transport)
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
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            await detailsGate.wait()
            return try detailsResponse(request.ids, provider: "catalog", explicit: false)
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.plays(through: transport)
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
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number == 1 { await detailsGate.wait() }
            return try detailsResponse(request.ids, provider: "catalog", explicit: request.number == 1)
        }
        let store = ItemFactsStore(service: service(transport))
        store.plays(through: transport)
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
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: "catalog")
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.plays(through: transport)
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
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number > 1 { await refreshGate.wait() }
            return try detailsResponse(request.ids, provider: "catalog", explicit: request.number == 1)
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.plays(through: transport)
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
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number == 2 { await oldDetailsGate.wait() }
            return try detailsResponse(request.ids, provider: "catalog", explicit: request.number < 3)
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.plays(through: transport)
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
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: "serving")
            }
            if request.number > 1 { throw URLError(.timedOut) }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.plays(through: transport)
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

    @Test func providerlessPlaybackDoesNotRewriteFacts() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try await insertAccount(in: database)
        let transport = PlaybackProviderTransport { request in
            if request.operationID == "playback" {
                return playbackResponse(itemId: "song", provider: nil)
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        store.plays(through: transport)
        store.playbackWaits = [0, 1, 1]
        store.request(["song", "other"])
        try await waitForState { store.facts(for: "song") != nil && store.facts(for: "other") != nil }
        store.setCurrentItem("song")
        try await waitForState { store.playback(for: "song") != nil }
        #expect(store.playback(for: "song")?.provider == nil)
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
            if request.operationID == "playback" {
                await playbackGate.wait()
                return playbackResponse(itemId: "song", provider: "serving")
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport), database: database, accountId: first.id)
        store.plays(through: transport)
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
            if request.operationID == "playback" {
                if request.number == 1 {
                    await playbackGate.wait()
                    return playbackResponse(itemId: "song", provider: "serving")
                }
                return playbackResponse(itemId: "other", provider: "catalog")
            }
            return try detailsResponse(request.ids, provider: "catalog")
        }
        let store = ItemFactsStore(service: service(transport))
        store.plays(through: transport)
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
            baseURL: transport.server.address, authorization: "test-token",
            deviceId: "facts-device", userId: "listener", isAllstarr: true
        ),
        capabilities: AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["tracksFacts": true, "playbackRequestStatus": true]
        ),
        session: transport.server.session
    )
}

/// The request id a song's stream answered with, as the player hands it on.
private func streamRequest(for itemId: String) -> String { "stream-\(itemId)" }

extension ItemFactsStore {
    /// Every song's stream has answered, and its playback is read from `transport`.
    fileprivate func plays(through transport: PlaybackProviderTransport) {
        playbackSession = transport.server.session
        streamRequestID = { streamRequest(for: $0) }
    }
}

private func insertAccount(in database: AppDatabase, user: String = "listener") async throws -> Account {
    let value = Account(
        serverId: "server", serverName: "Music", userId: user, userName: user,
        addresses: [URL(string: "https://music.example")!], isAllstarr: true
    )
    try await database.writer.write { db in try value.insert(db) }
    return value
}

// Without icons: each test's server has an address of its own, and these tests are about which service it is.
private func provider(_ id: String) -> AllstarrProvider {
    AllstarrProvider(id: id, name: id, iconURL: nil, glyphURL: nil)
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
    return #"{"id":"\#(id)","name":"\#(id)","iconUrl":null,"glyphUrl":null}"#
}

private func detailsResponse(_ ids: [String], provider: String?, explicit: Bool = true) throws -> String {
    let tracks = try ids.enumerated().map { index, id in
        let encoded = String(decoding: try JSONEncoder().encode(id), as: UTF8.self)
        return #"""
            {"id":"trk_\#(index)","aliases":[\#(encoded)],"isExternal":true,"canonicalRecordingId":"recording",
             "externalIds":{"isrc":"USABC2600001"},"provider":\#(providerResponse(provider)),
             "format":{"container":"flac","codec":"flac","bitDepth":24,"sampleRate":96000,"bitrate":2304000},
             "explicit":\#(explicit),"saved":true,"keep":{"state":"kept","progress":1},
             "match":{"state":"matched","confidence":0.99,"authority":"personal"},
             "lyrics":{"available":true,"format":"word","source":"server"}}
            """#
    }
    return #"{"tracks":[\#(tracks.joined(separator: ","))],"missing":[]}"#
}

/// A playback as allstarr answers for a stream's request id; `itemId` is the server's own name for the song.
private func playbackResponse(itemId: String, provider: String?, delivered: Bool = false) -> String {
    let audio =
        delivered ? #"{"container":"mp3","codec":"mp3","bitDepth":null,"sampleRate":44100,"bitrate":128000}"# : "null"
    return #"""
        {"playbackId":"0f8fad5bd9cb469fa16570867728950e","provider":\#(providerResponse(provider)),"cached":false,
         "delivered":\#(audio),"routeReason":null,"trackId":"\#(itemId)","startedAt":"2026-11-02T23:40:00Z"}
        """#
}

/// allstarr's own reads for these tests: songs' facts ("facts") and a playback by its stream's request ("playback"),
/// each numbered in its own count.
private actor PlaybackProviderTransport {
    struct Request: Sendable {
        let operationID: String
        let number: Int
        let ids: [String]
    }

    private final class Owner: @unchecked Sendable {
        private let lock = Mutex(())
        private weak var target: PlaybackProviderTransport?

        var transport: PlaybackProviderTransport? {
            get { lock.withLock { _ in target } }
            set { lock.withLock { _ in target = newValue } }
        }
    }

    nonisolated let server: ServerTestSession
    private nonisolated let asked = Mutex<[String]>([])

    private(set) var detailsCount = 0
    private(set) var completedDetailsCount = 0
    private(set) var playbackCount = 0
    private(set) var completedPlaybackCount = 0
    enum Event: Sendable { case detailsCount, completedDetailsCount, playbackCount, completedPlaybackCount }
    private var waiters: [(Event, Int, CheckedContinuation<Void, Never>)] = []
    private let reply: @Sendable (Request) async throws -> String

    init(reply: @escaping @Sendable (Request) async throws -> String) {
        self.reply = reply
        let owner = Owner()
        server = ServerTestSession { request in
            guard let transport = owner.transport else { throw URLError(.cancelled) }
            let body = try await transport.answer(request)
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                ))
            return (response, Data(body.utf8))
        }
        owner.transport = self
    }

    /// The paths asked for, in order.
    nonisolated var paths: [String] { asked.withLock { $0 } }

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
            if value(for: event) >= count {
                continuation.resume()
            } else {
                waiters.append((event, count, continuation))
            }
        }
    }

    private func answer(_ request: URLRequest) async throws -> String {
        let url = try #require(request.url)
        let path = url.path(percentEncoded: false)
        asked.withLock { $0.append(path) }
        let isFacts = path.hasSuffix("/allstarr/v1/tracks/facts")
        #expect(isFacts || path.contains("/allstarr/v1/playback/"))
        let recorded: Request
        if isFacts {
            let ids =
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "ids" }?.value?.split(separator: ",").map(String.init) ?? []
            detailsCount += 1
            recorded = Request(operationID: "facts", number: detailsCount, ids: ids)
        } else {
            playbackCount += 1
            recorded = Request(operationID: "playback", number: playbackCount, ids: [])
        }
        notifyWaiters()
        defer {
            if isFacts { completedDetailsCount += 1 } else { completedPlaybackCount += 1 }
            notifyWaiters()
        }
        return try await reply(recorded)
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
