import Foundation
import HTTPTypes
import Observation
import OpenAPIRuntime
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@MainActor
struct ItemFactsStoreTests {
    @Test(arguments: [false, true])
    func listeningFactsOverrideJellyfinOnlyWithPlayCounts(feature: Bool) async throws {
        let transport = ItemFactsStoreTransport { request in
            #expect(request.operationID == "tracksFacts")
            return #"""
                {"tracks":[{"id":"trk_song","aliases":["song"],"isExternal":false,"saved":false,"keep":{"state":"none"},
                  "lyrics":{"available":false},"playCount":7209,"lastPlayedAt":"2026-11-09T12:00:00.250Z"}],"missing":[]}
                """#
        }
        let capabilities = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["tracksFacts": true, "playCounts": feature]
        )
        let store = ItemFactsStore(service: itemFactsStoreService(transport, capabilities: capabilities))
        let jellyfinDate = Date(timeIntervalSince1970: 100)
        // While allstarr's own count is on its way there is none to show; the media server's isn't it.
        #expect(store.countsPlays == feature)
        #expect(store.awaitsPlays(of: "song") == feature)
        #expect(store.playCount(for: "song", fallback: 3) == (feature ? nil : 3))
        #expect(store.lastPlayedAt(for: "song", fallback: jellyfinDate) == (feature ? nil : jellyfinDate))
        store.request(["song"])
        await store.finishDetails()

        let facts = try #require(store.facts(for: "song"))
        let allstarrDate = Date(timeIntervalSince1970: 1_794_225_600.25)
        #expect(facts.playCount == 7209)
        #expect(facts.lastPlayedAt == allstarrDate)
        #expect(!store.awaitsPlays(of: "song"))
        #expect(store.playCount(for: "song", fallback: 3) == (feature ? 7209 : 3))
        #expect(store.lastPlayedAt(for: "song", fallback: jellyfinDate) == (feature ? allstarrDate : jellyfinDate))
    }

    @Test func unplayedAllstarrSongClearsJellyfinDateAndMissingCountsKeepFallbacks() async throws {
        let transport = ItemFactsStoreTransport { _ in
            #"""
            {"tracks":[
              {"id":"trk_unplayed","aliases":["unplayed"],"isExternal":false,"saved":false,"keep":{"state":"none"},
               "lyrics":{"available":false},"playCount":0,"lastPlayedAt":null},
              {"id":"trk_unknown","aliases":["unknown"],"isExternal":false,"saved":false,"keep":{"state":"none"},
               "lyrics":{"available":false}}
            ],"missing":[]}
            """#
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))
        store.request(["unplayed", "unknown"])
        await store.finishDetails()

        let unplayed = try #require(store.facts(for: "unplayed"))
        let unknown = try #require(store.facts(for: "unknown"))
        let date = Date(timeIntervalSince1970: 100)
        #expect(unplayed.playCount == 0 && unknown.playCount == nil)
        #expect(store.playCount(for: "unplayed", fallback: 3) == 0)
        #expect(store.lastPlayedAt(for: "unplayed", fallback: date) == nil)
        #expect(store.playCount(for: "unknown", fallback: 3) == 3)
        #expect(store.lastPlayedAt(for: "unknown", fallback: date) == date)
    }

    @Test func plainFavoriteWritesNotifyObserversWithoutReplacingTheAccount() {
        let store = ItemFactsStore()
        let generation = store.generation
        let changed = Mutex(false)
        #expect(store.isFavorite(for: "downloaded-song") == nil)
        store.setFavorite(true, for: "downloaded-song")
        let saved = withObservationTracking {
            store.isFavorite(for: "downloaded-song")
        } onChange: {
            changed.withLock { $0 = true }
        }
        #expect(saved == true)

        store.setFavorite(false, for: "downloaded-song")

        #expect(changed.withLock { $0 })
        #expect(store.isFavorite(for: "downloaded-song") == false)
        #expect(store.isFavorite(for: "unknown-song") == nil)
        #expect(store.generation == generation)
    }

    @Test func refreshingLyricsSelectionNotifiesObserversForTheSameSong() async throws {
        let transport = ItemFactsStoreTransport { request in
            #expect(request.operationID == "getLyricsSources")
            let selectedID = request.number == 1 ? "lrclib:one" : "lrclib:two"
            return
                #"{"sources":[],"chosen":{"sourceId":"\#(selectedID)","layer":"personal"},"revision":{"personal":{"id":"pin","revision":\#(request.number)},"household":null}}"#
        }
        let capabilities = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["lyricsSources": true]
        )
        let store = ItemFactsStore(service: itemFactsStoreService(transport, capabilities: capabilities))
        await store.loadSupplemental(for: "song")
        let generation = store.generation
        let changed = Mutex(false)
        let previous = withObservationTracking {
            store.lyricsSources(for: "song")?.chosen
        } onChange: {
            changed.withLock { $0 = true }
        }
        #expect(previous?.sourceId == "lrclib:one")

        await store.refresh(["song"])
        try await waitForState { store.lyricsSources(for: "song")?.chosen?.sourceId == "lrclib:two" }

        #expect(changed.withLock { $0 })
        #expect(store.lyricsSources(for: "song")?.chosen != previous)
        #expect(store.generation == generation)
        #expect(await transport.requests.count == 2)
    }

    /// A change of lyrics doesn't wait for `lyrics.updated`: its refresh drops what is remembered for that song,
    /// with and without a choice, and for no other. Any other refresh leaves the remembered lyrics alone.
    @Test(arguments: [true, false])
    func refreshingAfterALyricsChangeDropsTheSongsRememberedLyrics(dropsLyrics: Bool) async throws {
        let transport = ItemFactsStoreTransport { _ in "{}" }
        // A connection of its own, so events in other tests don't reach this prefetcher.
        let shared = itemFactsStoreConnection(transport)
        let connection = JellyfinConnection(
            baseURL: shared.baseURL, authorization: shared.authorization,
            deviceId: shared.deviceId, userId: shared.userId, isAllstarr: true,
            credentialGeneration: UUID()
        )
        let capabilities = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["lyricsSources": true]
        )
        let store = ItemFactsStore(
            service: itemFactsStoreService(transport, connection: connection, capabilities: capabilities)
        )
        let prefetcher = LyricsPrefetcher(loader: { _, _, _ in nil }, delay: .zero)
        prefetcher.use(accountId: nil, connection: connection)
        let chosen = AllstarrLyricsChosen(sourceId: "lrclib:one", layer: "automatic")
        _ = try await prefetcher.lyrics(itemId: "song", allstarrRich: false)
        _ = try await prefetcher.lyrics(itemId: "song", allstarrRich: false, selection: chosen)
        _ = try await prefetcher.lyrics(itemId: "other", allstarrRich: false)

        await store.refresh(["song"], dropsLyrics: dropsLyrics)

        let withoutChoice = prefetcher.cachedLyrics(itemId: "song", allstarrRich: false)
        let withChoice = prefetcher.cachedLyrics(itemId: "song", allstarrRich: false, selection: chosen)
        let other = prefetcher.cachedLyrics(itemId: "other", allstarrRich: false)
        #expect((withoutChoice == nil) == dropsLyrics)
        #expect((withChoice == nil) == dropsLyrics)
        #expect(other != nil)
    }

    @Test(arguments: ["getItemMatch", "getLyricsSources"])
    func supplementalFailuresRetryWithoutReloadingSuccessfulResults(failingOperation: String) async throws {
        let attempts = Mutex<[String: Int]>([:])
        let transport = ItemFactsStoreTransport { request in
            let attempt = attempts.withLock { counts in
                counts[request.operationID, default: 0] += 1
                return counts[request.operationID, default: 0]
            }
            if request.operationID == failingOperation, attempt == 1 { throw URLError(.timedOut) }
            if request.operationID == "getItemMatch" {
                return
                    #"{"state":"matched","confidence":0.98,"authority":"personal","current":null,"candidates":[],"revision":"match-1"}"#
            }
            #expect(request.operationID == "getLyricsSources")
            return #"{"sources":[],"chosen":null,"revision":{"personal":null,"household":null}}"#
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))
        await store.loadSupplemental(for: "song", includesMatch: true)
        #expect((store.match(for: "song") == nil) == (failingOperation == "getItemMatch"))
        #expect((store.lyricsSources(for: "song") == nil) == (failingOperation == "getLyricsSources"))

        await store.loadSupplemental(for: "song", includesMatch: true)
        #expect(store.match(for: "song")?.revision == "match-1")
        #expect(store.lyricsSources(for: "song") != nil)
        #expect(attempts.withLock { $0[failingOperation] } == 2)
        let other = failingOperation == "getItemMatch" ? "getLyricsSources" : "getItemMatch"
        #expect(attempts.withLock { $0[other] } == 1)

        await store.loadSupplemental(for: "song", includesMatch: true)
        #expect(await transport.requests.count == 3)
    }

    @Test func missingSupplementalResultsAreSuccessfulLoads() async {
        let transport = ItemFactsStoreTransport(status: .notFound) { _ in
            #"{"code":"not_found","error":"No facts for this song."}"#
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))
        await store.loadSupplemental(for: "song", includesMatch: true)
        await store.loadSupplemental(for: "song", includesMatch: true)

        #expect(store.match(for: "song") == nil)
        #expect(store.lyricsSources(for: "song") == nil)
        #expect(await transport.requests.count == 2)
    }

    @Test func nowPlayingLoadsLyricsSourcesWithoutTheSlowMatch() async {
        let transport = ItemFactsStoreTransport { request in
            #expect(request.operationID == "getLyricsSources")
            return #"{"sources":[],"chosen":null,"revision":{"personal":null,"household":null}}"#
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))
        await store.loadSupplemental(for: "song")
        await store.loadSupplemental(for: "song")
        #expect(store.lyricsSources(for: "song") != nil)
        #expect(await transport.requests.map(\.operationID) == ["getLyricsSources"])
    }

    @Test func mixReleaseAndReconnectEventsInvalidateScreenLoaders() async {
        let transport = ItemFactsStoreTransport { _ in
            Issue.record("Screen invalidations without requested songs must not load item details")
            return "{}"
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))
        let generation = store.generation
        for event in [AllstarrEvent.mixUpdated(mixId: "daily"), .releasesUpdated(count: 1), .resync] {
            let revision = store.libraryRevision
            await store.receive(event)
            #expect(store.libraryRevision != revision)
        }
        let revision = store.libraryRevision
        await store.receive(.playbackUpdated(itemId: "song"))
        #expect(store.libraryRevision == revision)
        #expect(store.generation == generation)
        #expect(await transport.requests.isEmpty)
    }

    @Test func overlappingRequestsCoalesceAndCachedRequestsStayLocal() async throws {
        let transport = ItemFactsStoreTransport { request in
            #expect(request.operationID == "tracksFacts")
            return try itemFactsStoreResponse(request.ids)
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))

        store.request(["one", "two", "one"])
        store.request(["two", "three"])
        try await waitForState {
            ["one", "two", "three"].allSatisfy { store.facts(for: $0) != nil }
        }

        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(Set(request.ids) == ["one", "two", "three"])
        #expect(store.facts(for: "one")?.audio?.sampleRate == 96_000)

        store.request(["three", "one", "three"])
        await store.finishDetails()
        #expect(await transport.requests.count == 1)
        #expect(store.facts(for: "one")?.saved == true)
    }

    @Test func keepEventInvalidatesCachedDetailsAndRefreshesRequestedSong() async throws {
        let transport = ItemFactsStoreTransport { request in
            #expect(request.operationID == "tracksFacts")
            return try itemFactsStoreResponse(
                request.ids,
                saved: request.number > 1,
                keepState: request.number == 1 ? "inProgress" : "kept",
                progress: request.number == 1 ? 0.25 : nil
            )
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))
        store.request(["song"])
        try await waitForState { store.facts(for: "song")?.keep.progress == 0.25 }
        #expect(store.facts(for: "song")?.saved == false)

        await store.receive(.keepUpdated(itemId: "song", state: .kept, progress: nil))
        try await waitForState {
            store.facts(for: "song")?.saved == true
                && store.facts(for: "song")?.keep.state == .kept
        }

        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.ids == ["song"] })
        #expect(store.facts(for: "song")?.keep.progress == nil)
    }

    @Test func disabledAndPlainServicesNeverReachTransport() async throws {
        let transport = ItemFactsStoreTransport { _ in
            Issue.record("Disabled song facts must not make requests")
            return "{}"
        }
        let missing = ItemFactsStore(service: itemFactsStoreService(transport, capabilities: nil))
        let shared = itemFactsStoreConnection(transport)
        let plainConnection = JellyfinConnection(
            baseURL: shared.baseURL, authorization: shared.authorization, deviceId: shared.deviceId,
            userId: shared.userId, isAllstarr: false
        )
        let plain = ItemFactsStore(service: itemFactsStoreService(transport, connection: plainConnection))
        let unsupported = ItemFactsStore(
            service: itemFactsStoreService(
                transport,
                capabilities: .init(serverVersion: "1", apiVersion: 1, features: [:])
            ))
        let disabled = ItemFactsStore()

        #expect(!disabled.isEnabled && !missing.isEnabled && !plain.isEnabled)
        for store in [disabled, missing, plain, unsupported] {
            store.request(["song"])
            await store.loadSupplemental(for: "song")
            await store.finishDetails()
            #expect(store.facts(for: "song") == nil)
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func libraryProviderDoesNotChangeSavedOrKeptBehavior(hasProvider: Bool, saved: Bool) async throws {
        let transport = ItemFactsStoreTransport { request in
            #expect(request.operationID == "tracksFacts")
            let provider =
                hasProvider
                ? #"{"id":"jellyfin","name":"Jellyfin","iconUrl":"/allstarr/v1/providers/jellyfin/icon"}"#
                : "null"
            return
                #"{"tracks":[{"id":"trk_song","aliases":["song"],"isExternal":false,"provider":\#(provider),"format":null,"explicit":null,"saved":\#(saved),"keep":{"state":"kept","progress":null},"match":null,"lyrics":{"available":false,"format":null,"source":null}}],"missing":[]}"#
        }
        let library = AllstarrCapabilities.LibrarySource(
            id: "jellyfin", name: "Jellyfin",
            iconUrl: "/allstarr/v1/providers/jellyfin/icon", glyphUrl: nil
        )
        let capabilities = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["tracksFacts": true], library: library
        )
        let store = ItemFactsStore(service: itemFactsStoreService(transport, capabilities: capabilities))
        store.request(["song"])
        try await waitForState { store.facts(for: "song") != nil }

        let source = store.source(for: store.facts(for: "song"))
        #expect(source.provider?.id == library.id)
        #expect(source.provider?.name == library.name)
        #expect(source.provider?.iconURL != nil)
        #expect(!source.canRematch)
        #expect(source.keep == nil)
        #expect(store.keep(for: ["song"]) == nil)
        #expect(store.isFavorite(for: "song") == saved)
    }

    @Test func librarySourceFollowsTheConnectedCapabilities() async {
        let transport = ItemFactsStoreTransport { _ in
            Issue.record("Resolving a library source must not make requests")
            return "{}"
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))
        let facts = ItemFacts(
            id: "song", isExternal: false, canonicalRecordingId: nil, isrc: nil,
            provider: nil, audio: nil, explicit: nil, saved: true,
            keep: .init(state: .none, progress: nil), match: nil,
            lyrics: .init(available: false, format: nil, source: nil)
        )
        #expect(store.source(for: facts).provider == nil)
        for id in ["jellyfin", "navidrome", "subsonic"] {
            let library = AllstarrCapabilities.LibrarySource(
                id: id, name: id.capitalized,
                iconUrl: "/allstarr/v1/providers/\(id)/icon", glyphUrl: nil
            )
            let capabilities = AllstarrCapabilities(
                serverVersion: "1", apiVersion: 1, features: [:], library: library
            )
            store.use(accountId: nil, connection: itemFactsStoreConnection(transport), capabilities: capabilities)
            #expect(store.source(for: facts).provider == library.provider)
        }

        let shared = itemFactsStoreConnection(transport)
        let plainConnection = JellyfinConnection(
            baseURL: shared.baseURL, authorization: shared.authorization, deviceId: shared.deviceId,
            userId: shared.userId, isAllstarr: false
        )
        let capabilities = AllstarrCapabilities(
            serverVersion: "1", apiVersion: 1, features: [:],
            library: .init(id: "jellyfin", name: "Jellyfin", iconUrl: "/icon", glyphUrl: nil)
        )
        store.use(accountId: nil, connection: plainConnection, capabilities: capabilities)
        #expect(store.source(for: facts).provider == nil)
        #expect(!store.source(for: facts).showsPlaybackSource)
        #expect(await transport.requests.isEmpty)
    }

    @Test func oldAccountResponseCannotPopulateReplacementStore() async throws {
        let gate = ItemFactsStoreResponseGate()
        defer { Task { await gate.open() } }
        let transport = ItemFactsStoreTransport { request in
            await gate.wait()
            return try itemFactsStoreResponse(request.ids)
        }
        let service = itemFactsStoreService(transport)
        let store = ItemFactsStore(service: service)
        store.request(["old-song"])
        await transport.waitForRequests(count: 1)
        let oldDetails = store.detailsCompletion
        let originalGeneration = store.generation

        store.use(accountId: UUID(), connection: nil, capabilities: nil)
        #expect(store.generation != originalGeneration)
        #expect(!store.isEnabled)
        await gate.open()
        let oldFacts = await service.details(for: ["old-song"])
        #expect(oldFacts["old-song"] != nil)
        await oldDetails?.value

        #expect(store.facts(for: "old-song") == nil)
        #expect(await transport.requests.count == 1)
    }

    @Test func storeEvictsLeastRecentlyUsedFactsWithoutChangingGeneration() async throws {
        let transport = ItemFactsStoreTransport { try itemFactsStoreResponse($0.ids) }
        let store = ItemFactsStore(service: itemFactsStoreService(transport), cacheLimit: 3)
        let generation = store.generation
        for id in ["one", "two", "three"] {
            store.request([id])
            try await waitForState { store.facts(for: id) != nil }
        }
        store.setFavorite(false, for: "three")
        #expect(store.facts(for: "one") != nil)
        store.setFavorite(false, for: "two")
        store.request(["four"])
        try await waitForState { store.facts(for: "four") != nil }

        #expect(store.facts(for: "three") == nil)
        #expect(store.isFavorite(for: "three") == nil)
        #expect(store.isFavorite(for: "two") == false)
        #expect(store.facts(for: "one") != nil)
        #expect(store.generation == generation)

        let count = await transport.requests.count
        store.request(["three"])
        try await waitForState { store.facts(for: "three") != nil }
        // The service keeps its own ten-minute details cache, so refilling the store is free.
        #expect(await transport.requests.count == count)
        #expect(store.facts(for: "four") == nil)
    }

    @Test func albumKeepOutlivesTheSongCacheAndReceivesEventsForEvictedSongs() async throws {
        let transport = ItemFactsStoreTransport { try itemFactsStoreResponse($0.ids) }
        let store = ItemFactsStore(service: itemFactsStoreService(transport))
        let ids = (0..<2_050).map { "song-\($0)" }
        #expect(store.keep(for: ids) == nil)
        store.request(ids)
        try await waitForState { store.keep(for: ids)?.state == .kept }
        #expect(store.facts(for: ids[0]) == nil)
        #expect(store.facts(for: ids[1]) == nil)
        let last = try #require(ids.last)
        #expect(store.facts(for: last) != nil)
        let requests = await transport.requests
        #expect(Set(requests.flatMap { $0.ids }) == Set(ids))

        await store.receive(.keepUpdated(itemId: ids[0], state: .inProgress, progress: 0.5))
        let progress = try #require(store.keep(for: ids))
        #expect(progress.state == .inProgress)
        #expect(progress.progress == (Double(ids.count - 1) + 0.5) / Double(ids.count))
        await store.receive(.keepUpdated(itemId: ids[0], state: .none, progress: nil))
        #expect(store.keep(for: ids) == nil)
        await store.receive(.keepUpdated(itemId: ids[0], state: .kept, progress: nil))
        #expect(store.keep(for: ids)?.state == .kept)

        store.use(accountId: UUID(), connection: nil, capabilities: nil)
        #expect(store.keep(for: ids) == nil)
    }

    @Test func albumKeepWaitsForAllMembersAndSurvivesUnrelatedSongEviction() async throws {
        let gate = ItemFactsStoreResponseGate()
        defer { Task { await gate.open() } }
        let transport = ItemFactsStoreTransport { request in
            let ids = request.ids
            if ids.contains("last") { await gate.wait() }
            return try itemFactsStoreResponse(ids)
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport), cacheLimit: 2)
        let ids = ["first", "second", "last"]
        #expect(store.keep(for: ids) == nil)
        for id in ids.prefix(2) {
            store.request([id])
            try await waitForState { store.facts(for: id) != nil }
        }
        store.request(["last"])
        await transport.waitForRequests(count: 3)
        #expect(store.keep(for: ids) == nil)
        await gate.open()
        try await waitForState { store.keep(for: ids)?.state == .kept }
        store.request(["unrelated"])
        try await waitForState { store.facts(for: "unrelated") != nil }
        #expect(store.facts(for: "first") == nil)
        #expect(store.keep(for: ids)?.state == .kept)
    }

    @Test func largeRequestDoesNotAccumulatePendingHistory() async throws {
        let transport = ItemFactsStoreTransport { try itemFactsStoreResponse($0.ids) }
        let store = ItemFactsStore(service: itemFactsStoreService(transport), cacheLimit: 4)
        let ids = (0..<10_000).map { "song-\($0)" }
        store.request(ids)
        try await waitForState { ids.suffix(4).allSatisfy { store.facts(for: $0) != nil } }

        let requests = await transport.requests
        #expect(Set(requests.flatMap { $0.ids }) == Set(ids.suffix(4)))
        #expect(store.facts(for: ids[0]) == nil)
    }

    @Test func resyncRequestsRecentDemandAndPlaybackInsteadOfCachedHistory() async throws {
        let transport = ItemFactsStoreTransport { try itemFactsStoreResponse($0.ids) }
        let capabilities = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["tracksFacts": true]
        )
        let store = ItemFactsStore(
            service: itemFactsStoreService(transport, capabilities: capabilities), cacheLimit: 512)
        store.setCurrentItem("playing")
        try await waitForState { store.facts(for: "playing") != nil }
        let ids = (0..<300).map { "song-\($0)" }
        store.request(ids)
        try await waitForState { ids.allSatisfy { store.facts(for: $0) != nil } }
        let previousCount = await transport.requests.count
        let generation = store.generation
        let expected = Set(ids.suffix(256)).union(["playing"])

        await store.receive(.resync)
        await transport.waitForRequests { requests in
            requests.dropFirst(previousCount).flatMap { $0.ids }.count == expected.count
        }
        await store.finishDetails()
        let requests = await transport.requests.dropFirst(previousCount)
        #expect(Set(requests.flatMap { $0.ids }) == expected)
        #expect(store.facts(for: ids[0]) != nil)
        #expect(store.generation == generation)
    }

    @Test func resyncKeepsSongsAlreadyOnTheirWay() async throws {
        let gate = ItemFactsStoreResponseGate()
        defer { Task { await gate.open() } }
        let transport = ItemFactsStoreTransport { request in
            await gate.wait()
            return try itemFactsStoreResponse(request.ids)
        }
        let store = ItemFactsStore(service: itemFactsStoreService(transport), cacheLimit: 512)
        let ids = (0..<300).map { "song-\($0)" }
        store.request(ids)
        await transport.waitForRequests(count: 3)

        await store.receive(.resync)
        await gate.open()
        try await waitForState { ids.allSatisfy { store.facts(for: $0) != nil } }
        await store.finishDetails()

        // Their answers were asked for after the gap, so none is cancelled or sent again (allstarr).
        #expect(await transport.requests.count == 3)
    }

    @Test func serviceEvictsLeastRecentlyUsedDetails() async throws {
        let transport = ItemFactsStoreTransport { try itemFactsStoreResponse($0.ids) }
        let service = AllstarrService(
            connection: itemFactsStoreConnection(transport), capabilities: itemFactsStoreCapabilities,
            transport: transport, cacheLimit: 3, session: transport.facts.session
        )
        _ = await service.details(for: ["one", "two", "three"])
        for id in ["one", "two", "three", "one"] { _ = await service.details(for: [id]) }
        _ = await service.details(for: ["four"])
        let count = await transport.requests.count

        let cachedOne = await service.details(for: ["one"])
        #expect(cachedOne["one"] != nil)
        #expect(await transport.requests.count == count)
        let reloadedTwo = await service.details(for: ["two"])
        #expect(reloadedTwo["two"] != nil)
        #expect(await transport.requests.count == count + 1)
        let last = try #require(await transport.requests.last)
        #expect(last.ids == ["two"])
    }

    @Test func songsAskedForWhileOthersAreOnTheirWayGoOutAtOnce() async throws {
        let gate = ItemFactsStoreResponseGate()
        defer { Task { await gate.open() } }
        let transport = ItemFactsStoreTransport { request in
            await gate.wait()
            return try itemFactsStoreResponse(request.ids)
        }
        let service = itemFactsStoreService(transport)
        let first = Task { await service.details(for: ["first"]) }
        await transport.waitForRequests(count: 1)

        let second = Task { await service.details(for: ["second"]) }
        try await transport.facts.waitForRequests(2)
        await gate.open()

        #expect(await first.value["first"] != nil)
        #expect(await second.value["second"] != nil)
        #expect(await transport.requests.map(\.ids) == [["first"], ["second"]])
    }

    @Test func overlappingBatchesAndResyncShareFourRequestSlots() async throws {
        let gate = ItemFactsStoreResponseGate()
        defer { Task { await gate.open() } }
        let transport = ItemFactsStoreTransport { request in
            await gate.wait()
            return try itemFactsStoreResponse(request.ids)
        }
        let service = itemFactsStoreService(transport)
        let firstIDs = (0..<900).map { "first-\($0)" }
        let secondIDs = (0..<600).map { "second-\($0)" }
        let first = Task { await service.details(for: firstIDs) }
        defer { first.cancel() }
        await transport.waitForRequests(count: 4)
        await service.invalidateAllDetails()
        let second = Task { await service.details(for: secondIDs) }
        defer { second.cancel() }
        // Give the actor's queued call the same scheduling opportunity as before.
        // Only completed suspension points consume this budget; a process pause cannot.
        for _ in 0..<15 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await transport.requests.count == 4)

        await gate.open()
        let firstValues = await first.value
        let secondValues = await second.value
        #expect(Set(firstValues.keys) == Set(firstIDs))
        #expect(Set(secondValues.keys) == Set(secondIDs))
        #expect(await transport.maximumConcurrentRequests == 4)
        let requests = await transport.requests
        #expect(requests.allSatisfy { $0.ids.count <= 100 })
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

/// The connection the transport's facts server answers.
private func itemFactsStoreConnection(_ transport: ItemFactsStoreTransport) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: transport.facts.address.appending(path: "jellyfin"),
        authorization: #"MediaBrowser Client="Songbird", DeviceId="facts-device", Token="facts-test-token""#,
        deviceId: "facts-device", userId: "facts-listener", isAllstarr: true
    )
}

// Every feature whose calls these tests answer: the generated client's, through the transport, and songs' facts,
// through its facts server.
private let itemFactsStoreCapabilities = AllstarrCapabilities(
    serverVersion: "2", apiVersion: 2,
    features: Dictionary(
        uniqueKeysWithValues: AllstarrCapabilities.Feature.allCases
            .filter { !allstarrOwnReaderFeatures.contains($0) || $0 == .tracksFacts }.map { ($0.rawValue, true) })
)

private func itemFactsStoreService(
    _ transport: ItemFactsStoreTransport,
    connection: JellyfinConnection? = nil,
    capabilities: AllstarrCapabilities? = itemFactsStoreCapabilities
) -> AllstarrService {
    AllstarrService(
        connection: connection ?? itemFactsStoreConnection(transport), capabilities: capabilities,
        transport: transport, session: transport.facts.session
    )
}

private func itemFactsStoreResponse(
    _ ids: [String],
    saved: Bool = true,
    keepState: String = "kept",
    progress: Double? = nil
) throws -> String {
    let progressJSON = progress.map { String($0) } ?? "null"
    let tracks = try ids.enumerated().map { index, id in
        let encodedID = String(decoding: try JSONEncoder().encode(id), as: UTF8.self)
        return #"""
            {"id":"trk_\#(index)","aliases":[\#(encodedID)],"isExternal":true,"canonicalRecordingId":null,
             "externalIds":{"isrc":"USABC2600001"},
             "provider":{"id":"orbit","name":"Orbit","iconUrl":"/allstarr/v1/providers/orbit/icon"},
             "format":{"container":"flac","codec":"flac","bitDepth":24,"sampleRate":96000,"bitrate":2304000},
             "explicit":true,"saved":\#(saved),"keep":{"state":"\#(keepState)","progress":\#(progressJSON)},
             "match":{"state":"matched","confidence":0.98,"authority":"household"},
             "lyrics":{"available":true,"format":"word","source":"server"}}
            """#
    }
    return #"{"tracks":[\#(tracks.joined(separator: ","))],"missing":[]}"#
}

private actor ItemFactsStoreResponseGate {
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

/// Answers the generated client's calls, and songs' facts (`operationID` "tracksFacts") through its facts server.
private actor ItemFactsStoreTransport: ClientTransport {
    struct Request: Sendable {
        let body: Data
        let operationID: String
        let number: Int
        /// The songs a facts read asks for.
        var ids: [String] = []
    }

    private final class Owner: @unchecked Sendable {
        private let lock = Mutex(())
        private weak var target: ItemFactsStoreTransport?

        var transport: ItemFactsStoreTransport? {
            get { lock.withLock { _ in target } }
            set { lock.withLock { _ in target = newValue } }
        }
    }

    nonisolated let facts: AllstarrTestServer

    private(set) var requests: [Request] = []
    private(set) var maximumConcurrentRequests = 0
    private var activeRequests = 0
    private var requestWaiters: [(@Sendable ([Request]) -> Bool, CheckedContinuation<Void, Never>)] = []
    private let status: HTTPResponse.Status
    private let reply: @Sendable (Request) async throws -> String

    init(status: HTTPResponse.Status = .ok, reply: @escaping @Sendable (Request) async throws -> String) {
        self.status = status
        self.reply = reply
        let owner = Owner()
        facts = AllstarrTestServer { request in
            guard let transport = owner.transport else { throw URLError(.cancelled) }
            return try await transport.answerFacts(request.ids)
        }
        owner.transport = self
    }

    private func answerFacts(_ ids: [String]) async throws -> AllstarrTestServer.Reply {
        let recorded = Request(body: Data(), operationID: "tracksFacts", number: requests.count + 1, ids: ids)
        requests.append(recorded)
        notifyRequestWaiters()
        activeRequests += 1
        maximumConcurrentRequests = max(maximumConcurrentRequests, activeRequests)
        defer { activeRequests -= 1 }
        return AllstarrTestServer.Reply(status: Int(status.code), body: try await reply(recorded))
    }

    func waitForRequests(count: Int) async {
        await waitForRequests { $0.count >= count }
        #expect(requests.count == count)
    }

    func waitForRequests(_ condition: @escaping @Sendable ([Request]) -> Bool) async {
        guard !condition(requests) else { return }
        await withCheckedContinuation { requestWaiters.append((condition, $0)) }
    }

    private func notifyRequestWaiters() {
        let pending = requestWaiters
        requestWaiters = []
        for (condition, continuation) in pending {
            if condition(requests) { continuation.resume() } else { requestWaiters.append((condition, continuation)) }
        }
    }

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let data = if let body { try await Data(collecting: body, upTo: 1_000_000) } else { Data() }
        let recorded = Request(body: data, operationID: operationID, number: requests.count + 1)
        requests.append(recorded)
        notifyRequestWaiters()
        activeRequests += 1
        maximumConcurrentRequests = max(maximumConcurrentRequests, activeRequests)
        defer { activeRequests -= 1 }
        let result = try await reply(recorded)
        var response = HTTPResponse(status: status)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(result.utf8)))
    }
}
