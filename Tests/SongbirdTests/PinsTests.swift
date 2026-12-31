import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import SongbirdModels
import Testing

@testable import ServerKit

@MainActor
struct PinsTests {
    @Test func customPreferencesReadModifyWritePreservesOtherKeysAndFields() async throws {
        let transport = PinsTransport(ids: "third,first,second", available: ["first", "second", "third"])
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        #expect(try await library.pins() == ["third", "first", "second"].map(playlist))
        try await library.setPins(["second", "third", "first"].map(playlist))
        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "second,third,first")
        #expect(
            preferences.customPrefs?.additionalProperties["pins"] == "playlist:second,playlist:third,playlist:first")
        #expect(preferences.customPrefs?.additionalProperties["anotherSetting"] == "keep-me")
        #expect(preferences.customPrefs?.additionalProperties.keys.contains("nullableSetting") == true)
        #expect(preferences.viewType == "Grid")
        #expect(preferences.sortBy == "SortName")
        let requests = await transport.requests
        #expect(
            requests.map(\.operationID) == [
                "GetDisplayPreferences", "GetDisplayPreferences", "UpdateDisplayPreferences",
            ])
        for request in requests {
            let path = try #require(request.request.path)
            let components = try #require(URLComponents(string: path))
            #expect(components.path == "/DisplayPreferences/songbird-pins")
            #expect(components.queryItems?.first(where: { $0.name == "client" })?.value == "Songbird")
            #expect(components.queryItems?.first(where: { $0.name == "userId" })?.value == "listener")
        }
    }

    @Test func refreshResolvesPlaylistsInPinOrder() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = PinsTransport(ids: "third,first,second", available: ["first", "second", "third"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["third", "first", "second"])
        #expect(store.playlists.map(\.name) == ["Playlist third", "Playlist first", "Playlist second"])
        #expect(store.errorMessage == nil)
    }

    @Test func launchRefreshesShareARecentSuccessAcrossEquivalentLibraries() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let transport = PinsTransport(ids: "first", available: ["first"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        await PlaylistPinStore.sharingRefreshes { await store.refresh() }
        try await Task.sleep(for: .milliseconds(290))
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        await PlaylistPinStore.sharingRefreshes { await store.refresh() }

        let requests = await transport.requests
        #expect(requests.filter { $0.operationID == "GetDisplayPreferences" }.count == 1)
        #expect(requests.filter { $0.operationID == "GetItems" }.count == 1)
        #expect(store.playlists.map(\.id) == ["first"])
    }

    @Test func concurrentLaunchRefreshesKeepTheirSharedRequestWhenACallerIsCancelled() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = PinsTransport(ids: "first", available: ["first"], holdsRead: true)
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))
        let first = Task { await store.refresh(force: false) }
        await transport.waitForRead()
        first.cancel()
        let second = Task { await store.refresh(force: false) }
        await Task.yield()
        await transport.releaseRead()
        await first.value
        await second.value

        let requests = await transport.requests
        #expect(requests.filter { $0.operationID == "GetDisplayPreferences" }.count == 1)
        #expect(requests.filter { $0.operationID == "GetItems" }.count == 1)
        #expect(store.playlists.map(\.id) == ["first"])
    }

    @Test func sharedRefreshSuccessExpiresAfterFiveSeconds() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var instant = ContinuousClock.now
        let transport = PinsTransport(ids: "first", available: ["first"])
        let store = PlaylistPinStore(defaults: defaults, now: { instant })
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh(force: false)
        instant = instant.advanced(by: .seconds(4))
        await store.refresh(force: false)
        #expect(await transport.requests.filter { $0.operationID == "GetDisplayPreferences" }.count == 1)
        instant = instant.advanced(by: .seconds(1))
        await store.refresh(force: false)
        #expect(await transport.requests.filter { $0.operationID == "GetDisplayPreferences" }.count == 2)
    }

    @Test func anEditFlushesBeforeASecondSharedRefreshReadsFreshPinsAndPlaylists() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = PinsTransport(ids: "first", available: ["first", "second"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh(force: false)
        store.pin(summary("second"))
        await store.refresh(force: false)

        #expect(store.playlists.map(\.id) == ["first", "second"])
        let requests = await transport.requests
        #expect(requests.filter { $0.operationID == "GetDisplayPreferences" }.count == 3)
        #expect(requests.filter { $0.operationID == "GetItems" }.count == 2)
        let write = try #require(requests.firstIndex { $0.operationID == "UpdateDisplayPreferences" })
        let refreshRead = try #require(requests.lastIndex { $0.operationID == "GetDisplayPreferences" })
        #expect(write < refreshRead)
    }

    @Test func explicitRefreshBypassesTheSharedSuccessAndRawPlaylistCache() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = PinsTransport(ids: "first", available: ["first"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh(force: false)
        await store.refresh()
        let requests = await transport.requests
        #expect(requests.filter { $0.operationID == "GetDisplayPreferences" }.count == 2)
        #expect(requests.filter { $0.operationID == "GetItems" }.count == 2)
    }

    @Test func failedSharedRefreshCanBeRetriedImmediately() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = PinsTransport(ids: "first", available: ["first"], isOffline: true)
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh(force: false)
        #expect(store.errorMessage != nil)
        let failedRequests = await transport.requests.count
        await transport.setOffline(false)
        await store.refresh(force: false)
        #expect(store.errorMessage == nil)
        #expect(store.playlists.map(\.id) == ["first"])
        #expect(await transport.requests.count > failedRequests)
    }

    @Test(arguments: ["account", "credentials", "server", "hidden"])
    func accountOrConnectionChangesDoNotReuseASharedPinRefresh(change: String) async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let transport = PinsTransport(ids: "first", available: ["first"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh(force: false)
        let next = JellyfinConnection(
            baseURL: URL(string: change == "server" ? "https://other.example" : "https://music.example")!,
            authorization: change == "credentials" ? "replacement-authorization" : "test-authorization",
            deviceId: "test-device", userId: "listener", isAllstarr: false,
            hiddenPlaylistIds: change == "hidden" ? ["another-playlist"] : []
        )
        store.use(
            accountID: change == "account" ? UUID() : account,
            library: JellyfinLibrary(connection: next, transport: transport))
        await store.refresh(force: false)
        #expect(await transport.requests.filter { $0.operationID == "GetDisplayPreferences" }.count == 2)
    }

    @Test func replacingAConnectionDiscardsItsInFlightPinRefresh() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let oldTransport = PinsTransport(ids: "old", available: ["old"], holdsRead: true)
        let replacement = PinsTransport(ids: "replacement", available: ["replacement"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: oldTransport))
        let oldRefresh = Task { await store.refresh(force: false) }
        await oldTransport.waitForRead()
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: replacement))
        await store.refresh(force: false)
        await oldTransport.releaseRead()
        await oldRefresh.value
        #expect(store.playlists.map(\.id) == ["replacement"])
        #expect(store.errorMessage == nil)
    }

    @Test func unknownIDsAreDroppedAndCleanedOnTheServer() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = PinsTransport(ids: "deleted,second,first,second", available: ["first", "second"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["second", "first"])
        await store.flush()
        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "second,first")
        #expect(preferences.customPrefs?.additionalProperties["anotherSetting"] == "keep-me")
    }

    @Test func cachedPinsAppearImmediatelyThenServerWins() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let cached = PlaylistPinStore(defaults: defaults)
        let cachedTransport = PinsTransport(ids: "cached", available: ["cached"])
        cached.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: cachedTransport))
        await cached.refresh()

        let transport = PinsTransport(ids: "server-second,server-first", available: ["server-first", "server-second"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        #expect(store.playlists.map(\.id) == ["cached"])
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["server-second", "server-first"])

        let offline = PlaylistPinStore(defaults: defaults)
        offline.use(accountID: account, library: nil)
        #expect(offline.playlists.map(\.id) == ["server-second", "server-first"])
        offline.use(accountID: UUID(), library: nil)
        #expect(offline.playlists.isEmpty)
        offline.use(accountID: account, library: nil)
        #expect(offline.playlists.map(\.id) == ["server-second", "server-first"])
    }

    @Test func legacyCachedPinsMigrateAsSynchronizedPins() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let cacheKey = "playlists.pins.\(account.uuidString)"
        defaults.set(
            Data(#"[{"id":"cached","name":"Playlist cached","songCount":18,"duration":4260}]"#.utf8), forKey: cacheKey)
        let transport = PinsTransport(ids: "server", available: ["cached", "server"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        #expect(store.playlists.map(\.id) == ["cached"])
        let data = try #require(defaults.data(forKey: cacheKey))
        let migrated = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(migrated["playlists"] != nil)

        await store.refresh()
        #expect(store.playlists.map(\.id) == ["server"])
        let requests = await transport.requests
        #expect(requests.allSatisfy { $0.operationID != "UpdateDisplayPreferences" })
    }

    @Test func failedRefreshKeepsTheAccountCache() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let cached = PlaylistPinStore(defaults: defaults)
        cached.use(accountID: account, library: nil)
        cached.pin(summary("offline"))
        let transport = PinsTransport(ids: "", available: [], isOffline: true)
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["offline"])
        #expect(store.errorMessage != nil)
    }

    @Test func failedWriteSurvivesStaleRefreshAndRetriesOnTheNextRefresh() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let transport = PinsTransport(ids: "first", available: ["first", "second"], failedWrites: 2)
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh()
        store.pin(summary("second"))
        await store.flush()
        #expect(store.errorMessage != nil)
        let stale = await transport.preferences
        #expect(stale.customPrefs?.additionalProperties["pinnedPlaylists"] == "first")

        await store.refresh()
        #expect(store.playlists.map(\.id) == ["first", "second"])
        #expect(store.errorMessage != nil)
        let cached = PlaylistPinStore(defaults: defaults)
        cached.use(accountID: account, library: nil)
        #expect(cached.playlists.map(\.id) == ["first", "second"])

        await store.refresh()
        #expect(store.playlists.map(\.id) == ["first", "second"])
        #expect(store.errorMessage == nil)
        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "first,second")
        #expect(preferences.customPrefs?.additionalProperties["anotherSetting"] == "keep-me")
        let requests = await transport.requests
        #expect(requests.filter { $0.operationID == "UpdateDisplayPreferences" }.count == 3)
    }

    @Test func failedWriteSurvivesAnOfflineAccountSwitchAndRetries() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let transport = PinsTransport(ids: "first", available: ["first", "second"], failedWrites: 1)
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: library)
        await store.refresh()
        store.pin(summary("second"))
        await store.flush()
        #expect(store.errorMessage != nil)

        await transport.setOffline(true)
        store.use(accountID: UUID(), library: nil)
        store.use(accountID: account, library: library)
        #expect(store.playlists.map(\.id) == ["first", "second"])
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["first", "second"])
        #expect(store.errorMessage != nil)

        await transport.setOffline(false)
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["first", "second"])
        #expect(store.errorMessage == nil)
        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "first,second")
        #expect(preferences.customPrefs?.additionalProperties["anotherSetting"] == "keep-me")
        #expect(preferences.customPrefs?.additionalProperties.keys.contains("nullableSetting") == true)
        #expect(preferences.viewType == "Grid")
        #expect(preferences.sortBy == "SortName")
    }

    @Test func recreatedStoreRetriesPendingPinsBeforeAcceptingServerPins() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let transport = PinsTransport(ids: "first", available: ["first", "second"], failedWrites: 2)
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        do {
            let store = PlaylistPinStore(defaults: defaults)
            store.use(accountID: account, library: library)
            await store.refresh()
            store.pin(summary("second"))
            await store.flush()
            #expect(store.errorMessage != nil)
        }
        do {
            let store = PlaylistPinStore(defaults: defaults)
            store.use(accountID: account, library: library)
            #expect(store.playlists.map(\.id) == ["first", "second"])
            await store.refresh()
            #expect(store.playlists.map(\.id) == ["first", "second"])
            #expect(store.errorMessage != nil)
        }
        do {
            let store = PlaylistPinStore(defaults: defaults)
            store.use(accountID: account, library: library)
            await store.refresh()
            #expect(store.playlists.map(\.id) == ["first", "second"])
            #expect(store.errorMessage == nil)
        }
        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "first,second")
        #expect(preferences.customPrefs?.additionalProperties["anotherSetting"] == "keep-me")
        let requests = await transport.requests
        #expect(requests.filter { $0.operationID == "UpdateDisplayPreferences" }.count == 3)

        let changedServer = PinsTransport(ids: "first", available: ["first", "second"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: changedServer))
        #expect(store.playlists.map(\.id) == ["first", "second"])
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["first"])
        let laterRequests = await changedServer.requests
        #expect(laterRequests.allSatisfy { $0.operationID != "UpdateDisplayPreferences" })
    }

    @Test func completedWriteAcknowledgesTheOutgoingAccountCache() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let otherAccount = UUID()
        let transport = PinsTransport(ids: "", available: ["first"], holdsRead: true)
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        store.pin(summary("first"))
        let write = Task { await store.flush() }
        await transport.waitForRead()
        store.use(accountID: otherAccount, library: nil)
        store.pin(summary("other-account"))
        await transport.releaseRead()
        await write.value
        #expect(store.playlists.map(\.id) == ["other-account"])
        #expect(store.errorMessage == nil)

        let changedServer = PinsTransport(ids: "server", available: ["first", "server"])
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: changedServer))
        #expect(store.playlists.map(\.id) == ["first"])
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["server"])
        let requests = await changedServer.requests
        #expect(requests.allSatisfy { $0.operationID != "UpdateDisplayPreferences" })
        store.use(accountID: otherAccount, library: nil)
        #expect(store.playlists.map(\.id) == ["other-account"])
    }

    @Test func completedOutgoingWriteDoesNotAcknowledgeNewerAccountEdits() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let transport = PinsTransport(ids: "", available: ["first", "second"], holdsRead: true)
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        store.pin(summary("first"))
        let write = Task { await store.flush() }
        await transport.waitForRead()
        store.use(accountID: UUID(), library: nil)
        store.use(accountID: account, library: nil)
        store.pin(summary("second"))
        await transport.releaseRead()
        await write.value
        #expect(store.playlists.map(\.id) == ["first", "second"])

        let retryTransport = PinsTransport(ids: "first", available: ["first", "second"])
        let recreated = PlaylistPinStore(defaults: defaults)
        recreated.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: retryTransport))
        await recreated.refresh()
        #expect(recreated.playlists.map(\.id) == ["first", "second"])
        let preferences = await retryTransport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "first,second")
        #expect(preferences.customPrefs?.additionalProperties["anotherSetting"] == "keep-me")
    }

    /// A new pin goes after the ones already pinned, and pinning one that is pinned leaves it where it is.
    @Test func aNewPinGoesAfterTheOthers() throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: nil)
        for id in ["first", "second", "third"] { store.pin(summary(id)) }
        #expect(store.playlists.map(\.id) == ["first", "second", "third"])
        store.pin(summary("first"))
        #expect(store.playlists.map(\.id) == ["first", "second", "third"])
    }

    /// Six pins at most: a seventh is refused and nothing changes; unpinning one makes
    /// room, and pinning one that is already pinned is never refused.
    @Test func aSeventhPinIsRefused() throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: nil)
        let six = ["one", "two", "three", "four", "five", "six"]
        for id in six {
            let pinned = store.pin(summary(id))
            #expect(pinned)
        }
        #expect(store.isFull)

        let seventh = store.pin(summary("seven"))
        #expect(!seventh)
        let favorites = store.pinFavorites()
        #expect(!favorites)
        #expect(store.pins.map(\.id) == six)
        let again = store.pin(summary("three"))
        #expect(again)

        store.unpin("two")
        #expect(!store.isFull)
        let afterRoom = store.pin(summary("seven"))
        #expect(afterRoom)
        #expect(store.pins.map(\.id) == ["one", "three", "four", "five", "six", "seven"])
    }

    /// Pins made before the limit: the first six in the listener's order stay, and the rest are unpinned on the
    /// server too, so every menu says what the page shows.
    @Test func pinsPastTheSixthAreUnpinnedWhenTheyAreRead() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ids = ["one", "two", "three", "four", "five", "six", "seven", "eight"]
        let transport = PinsTransport(ids: ids.joined(separator: ","), available: ids)
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))

        await store.refresh()
        #expect(store.playlists.map(\.id) == Array(ids.prefix(6)))
        await store.flush()

        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "one,two,three,four,five,six")
    }

    /// The favorite songs are a pin like a playlist: in the same order, saved in the same list under an id of
    /// their own, and left out where only playlists are listed.
    @Test func theFavoriteSongsArePinnedInOrderWithThePlaylists() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let transport = PinsTransport(ids: "first", available: ["first", "second"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: JellyfinLibrary(connection: connection(), transport: transport))
        await store.refresh()

        store.pinFavorites()
        store.pin(summary("second"))
        #expect(store.pins.map(\.id) == ["first", PlaylistPinStore.favoritesID, "second"])
        #expect(store.pins[1] == .favorites)
        #expect(store.playlists.map(\.id) == ["first", "second"])
        store.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(store.pins.map(\.id) == [PlaylistPinStore.favoritesID, "first", "second"])
        await store.flush()
        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "songbird-favorites,first,second")

        // Read back from the server it stays, though no playlist has that id; and another launch has it at once.
        await store.refresh()
        #expect(store.pins.map(\.id) == [PlaylistPinStore.favoritesID, "first", "second"])
        let relaunched = PlaylistPinStore(defaults: defaults)
        relaunched.use(accountID: account, library: nil)
        #expect(relaunched.pins.first == .favorites)

        store.unpin(PlaylistPinStore.favoritesID)
        #expect(store.pins.map(\.id) == ["first", "second"])
    }

    @Test func pinMoveAndUnpinPreserveOrderAndCoalesceWrites() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = PinsTransport(ids: "", available: ["first", "second", "third"])
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: JellyfinLibrary(connection: connection(), transport: transport))
        store.pin(summary("first"))
        store.pin(summary("second"))
        store.pin(summary("third"))
        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(store.playlists.map(\.id) == ["second", "third", "first"])
        store.unpin("first")
        #expect(store.playlists.map(\.id) == ["second", "third"])
        let before = await transport.requests
        #expect(before.isEmpty)
        await store.flush()
        let after = await transport.requests
        #expect(after.filter { $0.operationID == "UpdateDisplayPreferences" }.count == 1)
        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "second,third")
    }

    @Test func entryMoveUsesEntryIDAndZeroBasedIndex() async throws {
        let transport = PinsTransport(ids: "", available: [])
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        try await library.move(entryId: "entry-copy-2", inPlaylist: "night-drives", to: 3)
        let requests = await transport.requests
        let request = try #require(requests.first)
        #expect(request.operationID == "MoveItem")
        #expect(request.request.method == .post)
        #expect(request.request.path == "/Playlists/night-drives/Items/entry-copy-2/Move/3")
    }

    @Test func accountSwitchDiscardsAnInFlightRefresh() async throws {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let firstAccount = UUID()
        let secondAccount = UUID()
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: secondAccount, library: nil)
        store.pin(summary("second-account-cache"))
        let transport = PinsTransport(ids: "first-account-server", available: ["first-account-server"], holdsRead: true)
        store.use(accountID: firstAccount, library: JellyfinLibrary(connection: connection(), transport: transport))
        let refresh = Task { await store.refresh() }
        await transport.waitForRead()
        store.use(accountID: secondAccount, library: nil)
        await transport.releaseRead()
        await refresh.value
        #expect(store.playlists.map(\.id) == ["second-account-cache"])
        #expect(store.errorMessage == nil)
    }

    // MARK: - Albums and artists

    /// They are saved in a list of their own kind, and the list versions before them read holds only playlists: such a
    /// version drops an id it doesn't find among the playlists, and saves the list without it.
    @Test func albumsAndArtistsStayOutOfThePlaylistsList() async throws {
        let transport = PinsTransport(ids: "first", available: ["first", "second"], music: Self.music)
        let store = try makeStore()
        store.use(accountID: UUID(), library: library(transport))
        await store.refresh()
        store.pin(album("a1"))
        store.pinFavorites()
        store.pin(artist("r1"))
        store.pin(summary("second"))
        await store.flush()
        #expect(store.playlists.map(\.id) == ["first", "second"])
        #expect(await transport.saved("pinnedPlaylists") == "first,songbird-favorites,second")
        #expect(
            await transport.saved("pins")
                == "playlist:first,album:a1,playlist:songbird-favorites,artist:r1,playlist:second")
        #expect(await transport.saved("anotherSetting") == "keep-me")

        // Another device of the listener's has them in the same order, by name.
        let other = try makeStore()
        other.use(accountID: UUID(), library: library(transport))
        await other.refresh()
        #expect(other.pins.map(\.id) == ["first", "a1", PlaylistPinStore.favoritesID, "r1", "second"])
        #expect(other.pins[1] == .album(AlbumSummary(id: "a1", title: "Album a1", artist: "Artist of a1")))
        #expect(other.pins[3] == .artist(ArtistSummary(id: "r1", name: "Artist r1")))
        await other.flush()
        #expect(await transport.writes == 1)
    }

    /// A version that knows only playlists changes only their list; the albums and artists stay between them.
    @Test(arguments: [
        // Nothing changed.
        ("p1,p2", ["p1", "a1", "p2", "r1"]),
        // One was unpinned, all were, and one was pinned.
        ("p2", ["a1", "p2", "r1"]),
        ("", ["a1", "r1"]),
        ("p1,p2,p3", ["p1", "a1", "p2", "r1", "p3"]),
        // They were put in another order, one of them new.
        ("p2,p1", ["p2", "a1", "p1", "r1"]),
        ("p3,p1", ["p3", "a1", "r1", "p1"]),
    ])
    func anOlderVersionsSaveKeepsAlbumsAndArtists(playlists: String, expected: [String]) async throws {
        let transport = PinsTransport(
            ids: "p1,p2", available: ["p1", "p2", "p3"], pins: "playlist:p1,album:a1,playlist:p2,artist:r1",
            music: Self.music)
        await transport.saveAsAnOlderVersion(playlists)
        let store = try makeStore()
        store.use(accountID: UUID(), library: library(transport))
        await store.refresh()
        #expect(store.pins.map(\.id) == expected)
        #expect(store.errorMessage == nil)
    }

    /// Two devices take turns, each seeing what the other did.
    @Test func twoDevicesKeepEachOthersPins() async throws {
        let transport = PinsTransport(ids: "", available: ["p1", "p2"], music: Self.music)
        let account = UUID()
        let phone = try makeStore()
        let tablet = try makeStore()
        phone.use(accountID: account, library: library(transport))
        tablet.use(accountID: account, library: library(transport))
        phone.pin(album("a1"))
        phone.pin(summary("p1"))
        await phone.flush()
        await tablet.refresh()
        tablet.pin(artist("r1"))
        tablet.move(fromOffsets: [2], toOffset: 0)
        await tablet.flush()
        await phone.refresh()
        #expect(phone.pins.map(\.id) == ["r1", "a1", "p1"])
        phone.unpin("a1")
        await phone.flush()
        await tablet.refresh()
        #expect(tablet.pins.map(\.id) == ["r1", "p1"])
    }

    /// The tile has its name, artist and cover at once in a launch with no server.
    @Test func aPinnedAlbumAndArtistShowWithoutAServer() async throws {
        let account = UUID()
        let defaults = try makeDefaults()
        let cover = URL(string: "https://music.example/Items/a1/Images/Primary?tag=1")
        let pinned: [PlaylistPin] = [
            .album(
                AlbumSummary(
                    id: "a1", title: "Night Drives", artist: "Somebody", year: 2019, artworkURL: cover, songCount: 9)),
            .artist(ArtistSummary(id: "r1", name: "Somebody", artworkURL: cover, songCount: 40)),
        ]
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: account, library: nil)
        for pin in pinned { store.pin(pin) }

        let offline = PinsTransport(ids: "", available: [], isOffline: true)
        let relaunched = PlaylistPinStore(defaults: defaults)
        relaunched.use(accountID: account, library: library(offline))
        #expect(relaunched.pins == pinned)
        await relaunched.refresh()
        #expect(relaunched.pins == pinned)
        #expect(relaunched.errorMessage != nil)

        // Pinned without a server, they are saved on it as soon as it answers.
        let online = PinsTransport(ids: "", available: [], music: Self.music)
        relaunched.use(accountID: account, library: nil)
        relaunched.use(accountID: account, library: library(online))
        await relaunched.refresh()
        #expect(await online.saved("pins") == "album:a1,artist:r1")
    }

    @Test func aDeletedAlbumIsUnpinned() async throws {
        let transport = PinsTransport(
            ids: "p1", available: ["p1"], pins: "album:deleted,playlist:p1,artist:r1", music: Self.music)
        let store = try makeStore()
        store.use(accountID: UUID(), library: library(transport))
        await store.refresh()
        #expect(store.pins.map(\.id) == ["p1", "r1"])
        await store.flush()
        #expect(await transport.saved("pins") == "playlist:p1,artist:r1")
    }

    /// A lookup that fails says nothing about the album: it stays pinned as it was last known, and the playlists are
    /// read all the same.
    @Test func anAlbumThatCannotBeLookedUpStaysPinned() async throws {
        let transport = PinsTransport(
            ids: "p1", available: ["p1", "p2"], pins: "album:a1,playlist:p1", music: Self.music)
        let store = try makeStore()
        store.use(accountID: UUID(), library: library(transport))
        await store.refresh()
        #expect(store.pins.map(\.id) == ["a1", "p1"])

        await transport.failLookups()
        await transport.saveAsAnOlderVersion("p2")
        await store.refresh()
        #expect(store.pins.map(\.id) == ["a1", "p2"])
        #expect(store.errorMessage == nil)
        await store.flush()
        #expect(await transport.saved("pins") == "album:a1,playlist:p1")
        #expect(await transport.writes == 0)
    }

    @Test func pinsBelongToTheirAccount() async throws {
        let transport = PinsTransport(ids: "", available: [], music: Self.music)
        let first = UUID()
        let store = try makeStore()
        store.use(accountID: first, library: library(transport))
        store.pin(album("a1"))
        await store.flush()

        store.use(accountID: UUID(), library: library(PinsTransport(ids: "", available: [])))
        #expect(store.pins.isEmpty)
        await store.refresh()
        #expect(store.pins.isEmpty)
        store.use(accountID: first, library: nil)
        #expect(store.pins.map(\.id) == ["a1"])

        // Signed out nothing shows or can be pinned. Signing in again makes a new account here, and the server has
        // the pins.
        store.use(accountID: nil, library: nil)
        #expect(store.pins.isEmpty)
        let pinned = store.pin(album("a1"))
        #expect(!pinned)
        store.use(accountID: UUID(), library: library(transport))
        #expect(store.pins.isEmpty)
        await store.refresh()
        #expect(store.pins.map(\.id) == ["a1"])
    }

    /// A streamed album pinned elsewhere is looked up at its service after everything else; one the service doesn't
    /// have right now keeps its place unseen.
    @Test func streamedMusicPinnedElsewhereGetsItsName() async throws {
        let transport = PinsTransport(
            ids: "p1", available: ["p1"], pins: "album:ext-deezer-album-1,playlist:p1,artist:ext-tidal-artist-9",
            music: ["ext-deezer-album-1": "MusicAlbum"])
        let store = try makeStore()
        store.use(accountID: UUID(), library: library(transport, isAllstarr: true))
        await store.refresh()
        await store.waitForStreamedMusic()
        #expect(store.pins.map(\.id) == ["ext-deezer-album-1", "p1"])
        store.pin(summary("p2"))
        await store.flush()
        #expect(
            await transport.saved("pins")
                == "album:ext-deezer-album-1,playlist:p1,artist:ext-tidal-artist-9,playlist:p2")

        // Known by name, it isn't asked about again.
        let lookups = await transport.lookups(of: "ext-deezer-album-1")
        await store.refresh()
        await store.waitForStreamedMusic()
        #expect(await transport.lookups(of: "ext-deezer-album-1") == lookups)
    }

    /// The same account without allstarr can't open streamed music: its pins wait unseen for allstarr's return.
    @Test func streamedPinsAreHiddenOnAPlainServer() async throws {
        let transport = PinsTransport(ids: "p1", available: ["p1"], music: Self.music)
        let account = UUID()
        let store = try makeStore()
        store.use(accountID: account, library: library(transport, isAllstarr: true))
        store.pin(.album(AlbumSummary(id: "ext-deezer-album-1", title: "Streamed", artist: "Somebody")))
        store.pin(album("a1"))
        await store.flush()

        store.use(accountID: account, library: library(transport))
        await store.refresh()
        #expect(store.pins.map(\.id) == ["a1"])
        store.pin(artist("r1"))
        await store.flush()
        #expect(await transport.saved("pins") == "album:ext-deezer-album-1,album:a1,artist:r1")

        store.use(accountID: account, library: library(transport, isAllstarr: true))
        await store.refresh()
        #expect(store.pins.map(\.id) == ["ext-deezer-album-1", "a1", "r1"])
    }

    /// Kinds a later version adds keep their place when this one saves, as albums do with the versions before it.
    @Test func aKindThisVersionDoesNotKnowIsKept() async throws {
        let transport = PinsTransport(
            ids: "p1", available: ["p1"], pins: "genre:jazz,playlist:p1", music: Self.music)
        let store = try makeStore()
        store.use(accountID: UUID(), library: library(transport))
        await store.refresh()
        #expect(store.pins.map(\.id) == ["p1"])
        store.pin(album("a1"))
        await store.flush()
        #expect(await transport.saved("pins") == "genre:jazz,playlist:p1,album:a1")
    }

    /// Six in all, whatever they are. A version that counts only its playlists can go past that: nothing is unpinned
    /// behind its back, and the seventh shows once there is room.
    @Test func sixIsTheLimitForAllKindsTogether() async throws {
        let six = "playlist:p1,album:a1,album:a2,artist:r1,artist:r2,playlist:p2"
        let transport = PinsTransport(ids: "p1,p2", available: ["p1", "p2", "p3"], pins: six, music: Self.music)
        let store = try makeStore()
        store.use(accountID: UUID(), library: library(transport))
        await store.refresh()
        #expect(store.isFull)
        let seventh = store.pin(album("a3"))
        #expect(!seventh)
        let again = store.pin(album("a2"))
        #expect(again)
        await store.flush()

        await transport.saveAsAnOlderVersion("p1,p2,p3")
        await store.refresh()
        #expect(store.pins.map(\.id) == ["p1", "a1", "a2", "r1", "r2", "p2"])
        let unseen = store.pin(summary("p3"))
        #expect(!unseen)
        store.unpin("a1")
        #expect(store.pins.map(\.id) == ["p1", "a2", "r1", "r2", "p2", "p3"])
        await store.flush()
        #expect(await transport.saved("pinnedPlaylists") == "p1,p2,p3")
    }

    /// Pins from the app's earlier name move over once. With an emptied list that name was asked again, and pins taken
    /// off long ago came back.
    @Test func emptiedPinsDoNotBringBackTheOldNamesPins() async throws {
        let transport = PinsTransport(ids: nil, available: ["old"], renamedFrom: "old")
        #expect(try await library(transport).pins() == [playlist("old")])
        #expect(await transport.saved("pins") == "playlist:old")
        try await library(transport).setPins([])
        #expect(try await library(transport).pins().isEmpty)
    }

    /// allstarr's own ids open no page: only its services' do.
    @Test func onlyWhatOpensAgainCanBePinned() {
        #expect(album("a1").isPinnable)
        #expect(album("ext-deezer-album-1").isPinnable)
        #expect(!album("alb_1").isPinnable)
        #expect(!artist("art_1").isPinnable)
        #expect(PlaylistPin.favorites.isPinnable)
    }

    private static let music = [
        "a1": "MusicAlbum", "a2": "MusicAlbum", "a3": "MusicAlbum", "r1": "MusicArtist", "r2": "MusicArtist",
    ]

    private func makeDefaults() throws -> UserDefaults {
        let suite = "pins-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeStore() throws -> PlaylistPinStore { PlaylistPinStore(defaults: try makeDefaults()) }

    private func library(_ transport: PinsTransport, isAllstarr: Bool = false) -> JellyfinLibrary {
        JellyfinLibrary(connection: connection(isAllstarr: isAllstarr), transport: transport)
    }

    private func playlist(_ id: String) -> PinReference { PinReference(kind: .playlist, id: id) }

    private func album(_ id: String) -> PlaylistPin {
        .album(AlbumSummary(id: id, title: "Album \(id)", artist: "Artist of \(id)"))
    }

    private func artist(_ id: String) -> PlaylistPin { .artist(ArtistSummary(id: id, name: "Artist \(id)")) }

    private func summary(_ id: String) -> PlaylistSummary {
        PlaylistSummary(id: id, name: "Playlist \(id)", songCount: 18, duration: 4_260)
    }

    private func connection(isAllstarr: Bool = false) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example")!, authorization: "test-authorization",
            deviceId: "test-device", userId: "listener", isAllstarr: isAllstarr)
    }
}

private actor PinsTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let operationID: String
    }

    private(set) var preferences: Components.Schemas.DisplayPreferencesDto
    private(set) var requests: [RecordedRequest] = []
    private let available: [String]
    /// The albums and artists the server has, by id, with their Jellyfin type.
    private let music: [String: String]
    /// The playlists pinned under the app's earlier name.
    private let renamedFrom: String?
    private var failsLookups = false
    private var isOffline: Bool
    private var holdsRead: Bool
    private var failedWrites: Int
    private var heldRead: CheckedContinuation<Void, Never>?
    private var readObserver: CheckedContinuation<Void, Never>?

    init(
        ids: String?, available: [String], pins: String? = nil, music: [String: String] = [:],
        renamedFrom: String? = nil, isOffline: Bool = false, holdsRead: Bool = false, failedWrites: Int = 0
    ) {
        var custom: [String: String?] = ["anotherSetting": "keep-me", "nullableSetting": nil]
        if let ids { custom["pinnedPlaylists"] = ids }
        if let pins { custom["pins"] = pins }
        preferences = .init(
            viewType: "Grid", sortBy: "SortName", customPrefs: .init(additionalProperties: custom))
        self.available = available
        self.music = music
        self.renamedFrom = renamedFrom
        self.isOffline = isOffline
        self.holdsRead = holdsRead
        self.failedWrites = failedWrites
    }

    func setOffline(_ value: Bool) {
        isOffline = value
    }

    func failLookups() { failsLookups = true }

    var writes: Int { requests.filter { $0.operationID == "UpdateDisplayPreferences" }.count }

    func saved(_ key: String) -> String? { preferences.customPrefs?.additionalProperties[key] ?? nil }

    /// A version that pins only playlists sends everything back as it got it, except their list.
    func saveAsAnOlderVersion(_ ids: String) {
        preferences.customPrefs?.additionalProperties["pinnedPlaylists"] = ids
    }

    func lookups(of id: String) -> Int {
        requests.filter { $0.request.path?.contains(id) == true }.count
    }

    func waitForRead() async {
        if heldRead != nil { return }
        await withCheckedContinuation { readObserver = $0 }
    }

    func releaseRead() {
        holdsRead = false
        heldRead?.resume()
        heldRead = nil
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(RecordedRequest(request: request, operationID: operationID))
        if isOffline { throw URLError(.notConnectedToInternet) }
        switch operationID {
        case "GetDisplayPreferences":
            if holdsRead {
                await withCheckedContinuation { continuation in
                    heldRead = continuation
                    readObserver?.resume()
                    readObserver = nil
                }
            }
            if request.path?.contains("aloud-pins") == true {
                let custom = Components.Schemas.DisplayPreferencesDto.CustomPrefsPayload(
                    additionalProperties: renamedFrom.map { ["pinnedPlaylists": $0] } ?? [:])
                return json(
                    try JSONEncoder().encode(Components.Schemas.DisplayPreferencesDto(customPrefs: custom)))
            }
            return json(try JSONEncoder().encode(preferences))
        case "UpdateDisplayPreferences":
            if failedWrites > 0 {
                failedWrites -= 1
                return (HTTPResponse(status: .internalServerError), nil)
            }
            guard let body else { throw URLError(.badServerResponse) }
            let data = try await Data(collecting: body, upTo: 1_000_000)
            preferences = try JSONDecoder().decode(Components.Schemas.DisplayPreferencesDto.self, from: data)
            return (HTTPResponse(status: .noContent), nil)
        case "GetItems" where !Self.ids(in: request).isEmpty:
            if failsLookups { return (HTTPResponse(status: .internalServerError), nil) }
            let items = Self.ids(in: request).compactMap(item).joined(separator: ",")
            return json(Data("{\"Items\":[\(items)]}".utf8))
        case "GetItem":
            if failsLookups { return (HTTPResponse(status: .internalServerError), nil) }
            let id = request.path.flatMap(URLComponents.init(string:))?.path.split(separator: "/").last
            guard let item = id.map(String.init).flatMap(item) else { return (HTTPResponse(status: .notFound), nil) }
            return json(Data(item.utf8))
        case "GetItems":
            let items = available.map { "{\"Id\":\"\($0)\",\"Name\":\"Playlist \($0)\",\"ChildCount\":18}" }.joined(
                separator: ",")
            return json(Data("{\"Items\":[\(items)],\"TotalRecordCount\":\(available.count)}".utf8))
        case "MoveItem":
            return (HTTPResponse(status: .noContent), nil)
        default:
            throw URLError(.unsupportedURL)
        }
    }

    private static func ids(in request: HTTPRequest) -> [String] {
        let query = request.path.flatMap(URLComponents.init(string:))?.queryItems ?? []
        return query.filter { $0.name == "ids" }.flatMap { ($0.value ?? "").split(separator: ",").map(String.init) }
    }

    private func item(_ id: String) -> String? {
        guard let type = music[id] else { return nil }
        return type == "MusicArtist"
            ? "{\"Id\":\"\(id)\",\"Name\":\"Artist \(id)\",\"Type\":\"\(type)\"}"
            : "{\"Id\":\"\(id)\",\"Name\":\"Album \(id)\",\"AlbumArtist\":\"Artist of \(id)\",\"Type\":\"\(type)\"}"
    }

    private func json(_ data: Data) -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(data))
    }
}
