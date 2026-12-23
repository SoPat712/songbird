import Foundation
import LyricsKit
import OpenAPIRuntime
import SongbirdModels
import Testing

@testable import ServerKit

@MainActor
@Suite(.patientLimit)
struct NowPlayingLyricsLoaderTests {
    @Test func selectionArrivingDuringLoadKeepsTheLookupOnItsWay() async throws {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        let lookup = try #require(model.loadTask)

        // The lyrics sources answered first; the lookup on its way already answers for that choice.
        let selection = AllstarrLyricsChosen(sourceId: "lrclib:42", layer: "personal")
        model.update(request(selection: selection), connection: connection)
        #expect(model.state == .loading)
        probe.complete(0, with: .success(original))
        await lookup.value

        #expect(model.state == .showing(original, refreshing: false))
        #expect(!model.isLoading)
        #expect(probe.calls.count == 1)
    }

    @Test func theLoaderSaysWhichSongItsLyricsBelongTo() async throws {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        // Before it has been told about any song it follows none, not even "no song".
        #expect(!model.follows("song"))
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        let lookup = try #require(model.loadTask)
        probe.complete(0, with: .success(original))
        await lookup.value

        // The player has moved to the next song; the loader hasn't been told yet, so its lyrics are the last song's.
        #expect(model.follows("song"))
        #expect(!model.follows("next-song"))
        #expect(model.lyrics == original)
    }

    @Test func choosingLyricsDropsTheLookupOnItsWay() async throws {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        let lookup = try #require(model.loadTask)

        // The listener picked a version; the lookup asked for before the choice must not replace it.
        model.show(replacement, for: "song")
        probe.complete(0, with: .success(original))
        await lookup.value

        #expect(model.state == .showing(replacement, refreshing: false))
        #expect(model.loadTask == nil)
    }

    /// After choosing a version in Wrong lyrics the credit still named the old source. The lyrics
    /// remembered from before the choice came back while the song's sources were asked again. A confirmed save
    /// drops them, so the choice stays until allstarr answers; a failed save drops nothing, and they go back at once.
    @Test(arguments: [true, false])
    func aChosenVersionStaysUntilTheServerAnswersOnceItsSaveIsConfirmed(isSaved: Bool) async {
        let probe = NowPlayingLyricsProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let model = NowPlayingLyricsLoader()
        let answer = LyricsParser.lrc("[00:01]The new choice's lyrics")
        // The song's first lookup starts before its sources are known, so its lyrics are also remembered without
        // a choice.
        model.update(request(revision: prefetcher.revision), connection: connection, prefetcher: prefetcher)
        await probe.waitForCalls(1)
        let before = AllstarrLyricsChosen(sourceId: "lrclib:1", layer: "automatic")
        model.update(
            request(selection: before, revision: prefetcher.revision), connection: connection, prefetcher: prefetcher
        )
        probe.complete(0, with: .success(original))
        await model.loadTask?.value

        model.show(replacement, for: "song")
        if isSaved { LyricsPrefetcher.forget(["song"], accountId: accountId, connection: connection) }
        // The song's sources are asked again after the save, so for a moment the request has no choice.
        model.update(request(revision: prefetcher.revision), connection: connection, prefetcher: prefetcher)

        guard isSaved else {
            #expect(model.state == .showing(original, refreshing: false))
            #expect(probe.calls.count == 1)
            return
        }
        #expect(model.state == .showing(replacement, refreshing: true))
        await probe.waitForCalls(2)
        probe.complete(1, with: .success(answer))
        await model.loadTask?.value

        #expect(model.state == .showing(answer, refreshing: false))
        #expect(probe.calls.count == 2)
    }

    @Test func lyricsUpdatedDuringLoadRetriesWithoutWaitingForTheView() async {
        let probe = NowPlayingLyricsProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let model = NowPlayingLyricsLoader()
        model.update(request(revision: prefetcher.revision), connection: connection, prefetcher: prefetcher)
        await probe.waitForCalls(1)

        prefetcher.receive(.lyricsUpdated(itemId: "song", revision: .init(personal: nil, household: nil)))
        probe.complete(0, with: .failure(URLError(.cancelled)))
        await probe.waitForCalls(2)
        probe.complete(1, with: .success(replacement))
        await model.loadTask?.value

        #expect(model.state == .showing(replacement, refreshing: false))
        #expect(probe.calls.count == 2)
        let cached = prefetcher.cachedLyrics(itemId: "song", allstarrRich: true)
        #expect(cached?.lyrics == replacement)
    }

    @Test func aReconnectKeepsTheLyricsLookupOnItsWay() async {
        let probe = NowPlayingLyricsProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let model = NowPlayingLyricsLoader()
        model.update(request(revision: prefetcher.revision), connection: connection, prefetcher: prefetcher)
        await probe.waitForCalls(1)

        // A reconnect marks lyrics for refreshing; the lookup already on its way was asked for after it.
        prefetcher.receive(.resync)
        model.update(request(revision: prefetcher.revision), connection: connection, prefetcher: prefetcher)
        probe.complete(0, with: .success(original))
        while model.isLoading, probe.calls.count < 2 { await Task.yield() }

        #expect(probe.calls.count == 1)
        #expect(model.state == .showing(original, refreshing: false))
    }

    @Test func twoConsecutiveInvalidationsFinishWithTheNewestLyrics() async throws {
        let probe = NowPlayingLyricsProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let model = NowPlayingLyricsLoader()
        model.update(request(revision: prefetcher.revision), connection: connection, prefetcher: prefetcher)
        await probe.waitForCalls(1)
        let firstTask = try #require(model.loadTask)

        prefetcher.receive(.lyricsUpdated(itemId: "song", revision: .init(personal: nil, household: nil)))
        model.update(request(revision: prefetcher.revision), connection: connection, prefetcher: prefetcher)
        await probe.waitForCalls(2)
        let secondTask = try #require(model.loadTask)

        prefetcher.receive(.lyricsUpdated(itemId: "song", revision: .init(personal: nil, household: nil)))
        model.update(request(revision: prefetcher.revision), connection: connection, prefetcher: prefetcher)
        await probe.waitForCalls(3)
        probe.complete(2, with: .success(replacement))
        await model.loadTask?.value
        probe.complete(1, with: .failure(URLError(.cancelled)))
        probe.complete(0, with: .success(original))
        await secondTask.value
        await firstTask.value

        #expect(model.state == .showing(replacement, refreshing: false))
        #expect(!model.isLoading)
        #expect(probe.calls.count == 3)
    }

    @Test(arguments: [false, true])
    func changingSongsIgnoresTheOldLoadEvenWhenItFinishesLast(hasLyrics: Bool) async throws {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        let originalTask = try #require(model.loadTask)

        model.update(request(itemId: "other"), connection: connection)
        await probe.waitForCalls(2)
        #expect(model.lyrics == nil)
        probe.complete(1, with: .success(hasLyrics ? replacement : nil))
        await model.loadTask?.value
        probe.complete(0, with: .success(original))
        await originalTask.value

        #expect(model.state == (hasLyrics ? .showing(replacement, refreshing: false) : .none))
        #expect(!model.isLoading)
        #expect(probe.calls.map(\.itemId) == ["song", "other"])
    }

    @Test(arguments: [false, true])
    func offlineUsesOnlyCachedLyrics(hasCachedLyrics: Bool) {
        let probe = NowPlayingLyricsProbe()
        if hasCachedLyrics {
            probe.cached = LyricsCacheEntry(lyrics: original, fetchedAt: .now.advanced(by: .seconds(-601)))
        }
        let model = makeLoader(probe)
        model.update(request(isOffline: true), connection: connection)

        #expect(model.state == (hasCachedLyrics ? .showing(original, refreshing: false) : .waiting))
        #expect(!model.isLoading)
        #expect(model.loadTask == nil)
        #expect(probe.calls.isEmpty)
    }

    @Test func cachedLyricsStayVisibleUntilTheRefreshArrives() async {
        let probe = NowPlayingLyricsProbe()
        probe.cached = LyricsCacheEntry(lyrics: original, fetchedAt: .now.advanced(by: .seconds(-601)))
        let model = makeLoader(probe)
        model.update(request(), connection: connection)

        #expect(model.state == .showing(original, refreshing: true))
        await probe.waitForCalls(1)
        #expect(model.lyrics == original)
        probe.complete(0, with: .success(replacement))
        await model.loadTask?.value

        #expect(model.state == .showing(replacement, refreshing: false))
        #expect(!model.isLoading)
    }

    @Test(arguments: [false, true])
    func freshCacheFinishesSynchronouslyIncludingKnownMissingLyrics(hasLyrics: Bool) {
        let probe = NowPlayingLyricsProbe()
        probe.cached = LyricsCacheEntry(lyrics: hasLyrics ? original : nil, fetchedAt: .now)
        let model = makeLoader(probe)
        model.update(request(), connection: connection)

        #expect(model.state == (hasLyrics ? .showing(original, refreshing: false) : .none))
        #expect(model.loadTask == nil)
        #expect(probe.calls.isEmpty)
    }

    @Test func downloadedLyricsDoNotRefreshAnExpiredCacheEntry() {
        let probe = NowPlayingLyricsProbe()
        probe.cached = LyricsCacheEntry(lyrics: original, fetchedAt: .now.advanced(by: .seconds(-601)))
        let model = makeLoader(probe)
        model.update(request(isDownloaded: true), connection: connection)

        #expect(model.state == .showing(original, refreshing: false))
        #expect(model.loadTask == nil)
        #expect(probe.calls.isEmpty)
    }

    @Test(arguments: [Refresh.selection, .revision, .generation])
    func sameSongChangesKeepTheCurrentLyricsVisible(change: Refresh) async {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        probe.complete(0, with: .success(original))
        await model.loadTask?.value

        let updated = request(
            selection: change == .selection ? .init(sourceId: "lrclib:42", layer: "personal") : nil,
            generation: change == .generation ? UUID() : nil,
            revision: change == .revision ? UUID() : nil
        )
        model.update(updated, connection: connection)
        #expect(model.state == .showing(original, refreshing: true))
        await probe.waitForCalls(2)
        probe.complete(1, with: .success(replacement))
        await model.loadTask?.value

        #expect(model.state == .showing(replacement, refreshing: false))
    }

    @Test func aNewSongClearsPreviouslyDisplayedLyrics() async {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        probe.complete(0, with: .success(original))
        await model.loadTask?.value

        model.update(request(itemId: "other"), connection: connection)
        #expect(model.state == .loading)
        #expect(model.lyrics == nil)
        await probe.waitForCalls(2)
        probe.complete(1, with: .success(nil))
        await model.loadTask?.value

        #expect(model.state == .none)
    }

    @Test func goingOfflineDuringRefreshKeepsTheDisplayedLyrics() async throws {
        let probe = NowPlayingLyricsProbe()
        probe.cached = LyricsCacheEntry(lyrics: original, fetchedAt: .now.advanced(by: .seconds(-601)))
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        let refreshTask = try #require(model.loadTask)

        probe.cached = nil
        model.update(request(isOffline: true), connection: connection)
        #expect(model.state == .showing(original, refreshing: false))
        probe.complete(0, with: .success(replacement))
        await refreshTask.value

        #expect(model.state == .showing(original, refreshing: false))
        #expect(probe.calls.count == 1)
    }

    @Test(arguments: [false, true])
    func aFailedLoadAlwaysSettlesWithoutRemovingVisibleLyrics(hasLyrics: Bool) async {
        let probe = NowPlayingLyricsProbe()
        if hasLyrics {
            probe.cached = LyricsCacheEntry(lyrics: original, fetchedAt: .now.advanced(by: .seconds(-601)))
        }
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        probe.complete(0, with: .failure(URLError(.badServerResponse)))
        await model.loadTask?.value

        #expect(model.state == (hasLyrics ? .showing(original, refreshing: false) : .failed))
        #expect(!model.isLoading)
        #expect(probe.calls.count == 1)
    }

    /// Leaving home moves the account to its other address, in the middle of a song.
    @Test func theServersOtherAddressKeepsTheDisplayedLyrics() async {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        probe.complete(0, with: .success(original))
        await model.loadTask?.value

        // First no address answers, then the other one does.
        model.update(request(through: nil), connection: nil)
        #expect(model.lyrics == original)
        let away = JellyfinConnection(
            baseURL: URL(string: "https://away.example.test")!, authorization: "test-token", deviceId: "device",
            userId: "user", isAllstarr: true
        )
        model.update(request(through: away), connection: away)
        #expect(model.state == .showing(original, refreshing: true))
        await probe.waitForCalls(2)
        probe.complete(1, with: .success(replacement))
        await model.loadTask?.value
        #expect(model.state == .showing(replacement, refreshing: false))
    }

    /// In a dead spot the lookup fails once; the lyrics have to come back. The Jellyfin client wraps the error.
    @Test(arguments: [false, true])
    func aLostConnectionWaitsAndTriesAgainUntilTheLyricsArrive(isWrapped: Bool) async {
        func lost(_ code: URLError.Code) -> any Error {
            guard isWrapped else { return URLError(code) }
            return ClientError(
                operationID: "GetLyrics", operationInput: "song", causeDescription: "Transport threw an error.",
                underlyingError: URLError(code))
        }
        let probe = NowPlayingLyricsProbe()
        let model = NowPlayingLyricsLoader(
            cached: { _, _ in nil },
            loader: { request, _, _ in
                try await probe.load(itemId: request.itemId, selection: request.selection)
            }, retryDelay: { _ in .zero }, isOnline: { false })
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        probe.complete(0, with: .failure(lost(.notConnectedToInternet)))
        await probe.waitForCalls(2)

        #expect(model.state == .waiting)
        #expect(!model.isLoading)
        probe.complete(1, with: .failure(lost(.timedOut)))
        await probe.waitForCalls(3)
        probe.complete(2, with: .success(replacement))
        await model.loadTask?.value

        #expect(model.state == .showing(replacement, refreshing: false))
        #expect(probe.calls.count == 3)
    }

    /// A server that timed out while the phone had Wi-Fi said "Lyrics will load when you're back online".
    @Test func aSlowServerWithANetworkKeepsLoadingThenSaysItCouldntInsteadOfOffline() async {
        let probe = NowPlayingLyricsProbe()
        let model = NowPlayingLyricsLoader(
            cached: { _, _ in nil },
            loader: { request, _, _ in
                try await probe.load(itemId: request.itemId, selection: request.selection)
            }, retryDelay: { _ in .zero }, isOnline: { true })
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        probe.complete(0, with: .failure(URLError(.timedOut)))
        await probe.waitForCalls(2)

        #expect(model.state == .loading)
        probe.complete(1, with: .failure(URLError(.timedOut)))
        await probe.waitForCalls(3)
        #expect(model.state == .failed)
        probe.complete(2, with: .success(replacement))
        await model.loadTask?.value

        #expect(model.state == .showing(replacement, refreshing: false))
    }

    @Test func retryDelaysGrowToOnceAMinute() {
        #expect(
            (0..<5).map(NowPlayingLyricsLoader.retryDelay) == [
                .seconds(5), .seconds(15), .seconds(30), .seconds(60), .seconds(60),
            ])
    }

    @Test func anEmptyRefreshKeepsTheDisplayedLyrics() async {
        let probe = NowPlayingLyricsProbe()
        probe.cached = LyricsCacheEntry(lyrics: original, fetchedAt: .now.advanced(by: .seconds(-601)))
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        probe.complete(0, with: .success(nil))
        await model.loadTask?.value

        #expect(model.state == .showing(original, refreshing: false))
    }

    @Test func invalidationRetryIsBoundedAndStillReachesATerminalState() async {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)
        probe.complete(0, with: .failure(CancellationError()))
        await probe.waitForCalls(2)
        probe.complete(1, with: .failure(CancellationError()))
        await model.loadTask?.value

        #expect(model.state == .failed)
        #expect(!model.isLoading)
        #expect(probe.calls.count == 2)
    }

    @Test func missingSongIsIdleAndMissingConnectionIsTerminal() {
        let probe = NowPlayingLyricsProbe()
        let model = makeLoader(probe)
        model.update(request(itemId: nil), connection: nil)
        #expect(model.state == .idle)

        model.update(request(), connection: nil)
        #expect(model.state == .failed)
        #expect(!model.isLoading)
        #expect(probe.calls.isEmpty)
    }

    enum Refresh: Equatable, Sendable {
        case selection, revision, generation
    }

    @Test func savedLyricsShowBeforeTheServerAnswersAndTheAnswerIsSaved() async {
        let probe = NowPlayingLyricsProbe()
        var saved: [Lyrics] = []
        let model = NowPlayingLyricsLoader(
            cached: { _, _ in nil },
            loader: { request, _, _ in
                try await probe.load(itemId: request.itemId, selection: request.selection)
            }, stored: { _ in self.original }, store: { lyrics, _ in saved.append(lyrics) })
        model.update(request(), connection: connection)
        await probe.waitForCalls(1)

        #expect(model.state == .showing(original, refreshing: true))
        probe.complete(0, with: .success(replacement))
        await model.loadTask?.value
        #expect(model.state == .showing(replacement, refreshing: false))
        #expect(saved == [replacement])
    }

    @Test(arguments: [false, true])
    func offlineShowsSavedLyrics(hasSavedLyrics: Bool) async {
        let probe = NowPlayingLyricsProbe()
        let model = NowPlayingLyricsLoader(
            cached: { _, _ in nil },
            loader: { request, _, _ in
                try await probe.load(itemId: request.itemId, selection: request.selection)
            }, stored: { _ in hasSavedLyrics ? self.original : nil })
        model.update(request(isOffline: true), connection: connection)
        await model.loadTask?.value

        #expect(model.state == (hasSavedLyrics ? .showing(original, refreshing: false) : .waiting))
        #expect(probe.calls.isEmpty)
    }

    @Test func savedLyricsKeyFollowsTheSongAndChoice() {
        let plain = NowPlayingLyricsLoader.storedKey(request())
        let chosen = NowPlayingLyricsLoader.storedKey(
            request(selection: AllstarrLyricsChosen(sourceId: "lrclib", layer: "synced"))
        )
        #expect(plain != nil)
        #expect(plain != chosen)
        #expect(NowPlayingLyricsLoader.storedKey(request(itemId: nil)) == nil)
    }

    private let accountId = UUID()
    private let original = LyricsParser.lrc("[00:01]Original lyrics")
    private let replacement = LyricsParser.lrc("[00:01]Updated lyrics")
    private var connection: JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-token",
            deviceId: "device", userId: "user", isAllstarr: true
        )
    }

    private func request(through connection: JellyfinConnection?) -> NowPlayingLyricsRequest {
        NowPlayingLyricsRequest(
            itemId: "song",
            source: ItemFactsConnectionID(accountId: accountId, connection: connection, capabilities: nil),
            allstarrRich: true
        )
    }

    private func request(
        itemId: String? = "song", selection: AllstarrLyricsChosen? = nil,
        generation: UUID? = nil, revision: UUID? = nil,
        isOffline: Bool = false, isDownloaded: Bool = false
    ) -> NowPlayingLyricsRequest {
        NowPlayingLyricsRequest(
            itemId: itemId,
            source: ItemFactsConnectionID(accountId: accountId, connection: connection, capabilities: nil),
            allstarrRich: true, selection: selection, generation: generation, revision: revision,
            isOffline: isOffline, isDownloaded: isDownloaded
        )
    }

    private func makeLoader(_ probe: NowPlayingLyricsProbe) -> NowPlayingLyricsLoader {
        NowPlayingLyricsLoader(
            cached: { _, _ in probe.cached },
            loader: { request, _, _ in
                try await probe.load(itemId: request.itemId, selection: request.selection)
            })
    }

    private func makePrefetcher(_ probe: NowPlayingLyricsProbe) -> LyricsPrefetcher {
        LyricsPrefetcher(
            loader: { _, itemId, _ in
                try await probe.load(itemId: itemId, selection: nil)
            }, delay: .zero)
    }
}

@MainActor
private final class NowPlayingLyricsProbe {
    struct Call {
        let itemId: String?
        let selection: AllstarrLyricsChosen?
    }

    var cached: LyricsCacheEntry?
    private(set) var calls: [Call] = []
    private var pending: [Int: CheckedContinuation<Lyrics?, any Error>] = [:]
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func load(itemId: String?, selection: AllstarrLyricsChosen?) async throws -> Lyrics? {
        let index = calls.count
        return try await withCheckedThrowingContinuation { continuation in
            pending[index] = continuation
            calls.append(Call(itemId: itemId, selection: selection))
            let ready = waiters.filter { $0.count <= calls.count }
            waiters.removeAll { $0.count <= calls.count }
            for waiter in ready { waiter.continuation.resume() }
        }
    }

    func waitForCalls(_ count: Int) async {
        guard calls.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func complete(_ index: Int, with result: Result<Lyrics?, any Error>) {
        guard let continuation = pending.removeValue(forKey: index) else {
            Issue.record("No pending lyrics lookup at index \(index)")
            return
        }
        continuation.resume(with: result)
    }
}
