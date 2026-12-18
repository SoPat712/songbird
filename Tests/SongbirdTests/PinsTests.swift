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
        #expect(try await library.pinnedPlaylistIds() == ["third", "first", "second"])
        try await library.setPinnedPlaylistIds(["second", "third", "first"])
        let preferences = await transport.preferences
        #expect(preferences.customPrefs?.additionalProperties["pinnedPlaylists"] == "second,third,first")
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

    private func summary(_ id: String) -> PlaylistSummary {
        PlaylistSummary(id: id, name: "Playlist \(id)", songCount: 18, duration: 4_260)
    }

    private func connection() -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example")!, authorization: "test-authorization",
            deviceId: "test-device", userId: "listener", isAllstarr: false)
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
    private var isOffline: Bool
    private var holdsRead: Bool
    private var failedWrites: Int
    private var heldRead: CheckedContinuation<Void, Never>?
    private var readObserver: CheckedContinuation<Void, Never>?

    init(ids: String, available: [String], isOffline: Bool = false, holdsRead: Bool = false, failedWrites: Int = 0) {
        preferences = .init(
            viewType: "Grid", sortBy: "SortName",
            customPrefs: .init(additionalProperties: [
                "pinnedPlaylists": ids, "anotherSetting": "keep-me", "nullableSetting": nil,
            ]))
        self.available = available
        self.isOffline = isOffline
        self.holdsRead = holdsRead
        self.failedWrites = failedWrites
    }

    func setOffline(_ value: Bool) {
        isOffline = value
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

    private func json(_ data: Data) -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(data))
    }
}
