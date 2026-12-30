import Foundation
import Observation
import ServerKit
import SongbirdModels

@MainActor
@Observable
final class SearchModel {
    private(set) var source: LibrarySourceID?
    private(set) var query = ""
    private(set) var isLyrics = false
    private(set) var results: SearchResults?
    private(set) var rankedSnapshot: RankedSearchSnapshot?
    private(set) var lyricHits: [LyricSearchHit] = []
    private(set) var lyricArtworkURLs: [String: URL] = [:]
    /// Songs that lyrics services found for the line, less those already among the library's matches.
    private(set) var serviceLyricHits: [ServiceLyricHit] = []
    private(set) var lyricServicesUnavailable: [String] = []
    /// The lyrics services are being asked, or will be once typing has paused.
    private(set) var isSearchingLyricServices = false
    /// The All tab's Lyrics section: songs whose lyrics hold the typed line (the library's stored lyrics only; the
    /// lyrics services stay on the Lyrics tab).
    private(set) var allLyricHits: [LyricSearchHit] = []
    private(set) var allLyricArtworkURLs: [String: URL] = [:]
    /// The library's lyrics are being asked for an All search that reads as a line, and haven't answered. The top
    /// of the tab waits on it for a long line (`searchLead`), for a few seconds at most.
    private(set) var awaitsAllLyrics = false
    @ObservationIgnored private var allLyricsTask: Task<Void, Never>?
    @ObservationIgnored private var allLyricsWait: Task<Void, Never>?
    /// The library's lyric answers for the last few lines searched, so going from All to Lyrics and back, or
    /// retyping a line, doesn't wait for the same answer again: it takes the server a second or more.
    @ObservationIgnored private var lyricAnswers: [String: [LyricSearchHit]] = [:]
    @ObservationIgnored private var lyricAnswersSource: LibrarySourceID?
    /// The services' first answer (songs without what they play), held until the library's own matches for the
    /// same search are on screen, so one search's services never sit under another's library.
    @ObservationIgnored private var earlyServiceLyrics: ServiceLyricSearch?
    @ObservationIgnored private var hasLyricLibraryAnswer = false
    /// The services' last answer hasn't come: an earlier one may still be shown.
    @ObservationIgnored private var awaitsServiceLyrics = false
    private(set) var resultsQuery = ""
    private(set) var isLoading = false
    private(set) var isSearchingServices = false
    private(set) var hasError = false
    private var generation = UUID()
    private var streamedResults: SearchStreamResults?
    /// The search whose answer `results` holds. While a newer search is on its way the previous answer stays on
    /// screen (no flashing placeholders while typing) and is replaced by the first new one.
    private var resultsRequest: UUID?
    @ObservationIgnored private var snapshotCoalescer: RankedSearchCoalescer?
    /// What the chosen place alone has for the search on screen, on a server that can search one.
    private(set) var placeAnswer: SearchPlaceAnswer?
    private(set) var isSearchingPlace = false
    @ObservationIgnored private var placeRequest = UUID()
    /// The request that `placeAnswer` came with.
    @ObservationIgnored private var placeAnswerRequest: UUID?

    /// Searches one of the places the results come from. Until its first hits are here, and also when it has none or
    /// can't be asked, the page lists what the search of everything found there. Coming back to the page asks the same
    /// again: the list stays as it was left, and nothing is asked when it was whole.
    func search(
        in place: SearchPlace?, query: String, source: LibrarySourceID, connection: MusicAccountConnection?,
        capabilities: AllstarrCapabilities?
    ) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        placeRequest = request
        isSearchingPlace = false
        if let answer = placeAnswer, place.map({ answer.isAbout($0, query: query, source: source) }) != true {
            placeAnswer = nil
        }
        guard let place, !place.sourceIDs.isEmpty, let connection, connection.isAllstarr,
            let jellyfin = connection.jellyfin, !OfflinePages.isOffline(accountID: source.accountID)
        else {
            placeAnswer = nil
            return
        }
        if placeAnswer?.covers(place) == true { return }
        let search = AllstarrSearchStream(connection: jellyfin)
        guard search.searchesSources(for: query, capabilities: capabilities) else { return }
        isSearchingPlace = true
        defer { if placeRequest == request { isSearchingPlace = false } }
        // More than the search of everything takes: here nothing else shares the list.
        try? await search.search(
            query, sources: place.sourceIDs.sorted(), limit: 100, capabilities: capabilities, looksTwice: true
        ) { [weak self] snapshot in
            await self?.receive(
                snapshot, of: place, query: query, source: source, request: request,
                ranksTop: capabilities?.supports(.rankedSearch) == true)
        }
    }

    private func receive(
        _ snapshot: RankedSearchSnapshot, of place: SearchPlace, query: String, source: LibrarySourceID, request: UUID,
        ranksTop: Bool
    ) {
        guard placeRequest == request, !Task.isCancelled else { return }
        var ranked = RankedSearchResults()
        ranked.receive(snapshot, ranksTop: ranksTop)
        let answer = SearchPlaceAnswer(
            place: place, query: query, source: source, results: ranked.results, sections: snapshot.sections,
            isWhole: snapshot.done && snapshot.late.isEmpty)
        let count = answer.count
        guard count > 0 else { return }
        // The list left on the page stays until this one has as much: its first hits alone would shorten it.
        if placeAnswerRequest != request, !answer.isWhole, let left = placeAnswer, count < left.count { return }
        placeAnswer = answer
        placeAnswerRequest = request
    }

    func search(
        query: String, source: LibrarySourceID, connection: MusicAccountConnection?,
        isLyrics: Bool, capabilities: AllstarrCapabilities?
    ) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        generation = request
        snapshotCoalescer?.cancel()
        snapshotCoalescer = nil
        isSearchingServices = false
        streamedResults = nil
        if self.source != source || self.isLyrics != isLyrics {
            results = nil
            rankedSnapshot = nil
            resultsQuery = ""
        }
        // While a line is still being typed its last matches stay: clearing them here showed placeholders on every
        // keystroke, then the same songs again.
        // They are replaced when the new answer comes.
        let keepsLyricMatches = isLyrics && self.isLyrics && self.source == source && query.count >= 2
        if !keepsLyricMatches {
            lyricHits = []
            lyricArtworkURLs = [:]
            serviceLyricHits = []
            lyricServicesUnavailable = []
        }
        isSearchingLyricServices = false
        earlyServiceLyrics = nil
        hasLyricLibraryAnswer = false
        awaitsServiceLyrics = false
        allLyricsTask?.cancel()
        allLyricsTask = nil
        allLyricsWait?.cancel()
        allLyricsWait = nil
        // Like the other results, the section stays through typing and is replaced by the next answer; it goes at
        // once only when what is typed no longer reads as a line.
        if isLyrics || self.source != source || !LyricSearchLine.readsAsLine(query) {
            allLyricHits = []
            allLyricArtworkURLs = [:]
        }
        if lyricAnswersSource != source {
            lyricAnswers = [:]
            lyricAnswersSource = source
        }
        let asksLyricsForAll =
            !isLyrics && Self.asksLyricsForAll(query, connection: connection, capabilities: capabilities)
        if asksLyricsForAll, let connection, let answer = lyricAnswers[query] {
            // Asked before: the section and the top of the tab have their answer at once.
            showLyricsForAll(answer, query: query, baseURL: connection.baseURL)
        }
        awaitsAllLyrics = asksLyricsForAll && lyricAnswers[query] == nil
        self.source = source
        self.query = query
        self.isLyrics = isLyrics
        hasError = false
        guard !query.isEmpty, !isLyrics || query.count >= 2 else {
            results = nil
            rankedSnapshot = nil
            resultsQuery = ""
            isLoading = false
            awaitsAllLyrics = false
            return
        }
        isLoading = true
        defer {
            if generation == request {
                snapshotCoalescer?.cancel()
                isLoading = false
                isSearchingServices = false
                isSearchingLyricServices = false
            }
        }
        if !isLyrics, OfflinePages.isOffline(accountID: source.accountID) {
            // Offline the search looks through what is on this iPhone and asks the server nothing.
            results = OnPhoneSearch.results(
                for: query, in: OnPhoneLibrary.shared.listedTracks(accountID: source.accountID)
            )
            rankedSnapshot = nil
            resultsRequest = request
            resultsQuery = query
            awaitsAllLyrics = false
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(isLyrics ? 300 : 250))
            try Task.checkCancellation()
            guard let connection else { throw URLError(.notConnectedToInternet) }
            if !isLyrics {
                searchLyricsForAll(query, connection: connection, capabilities: capabilities, request: request)
            }
            if isLyrics {
                guard connection.capabilities.lyrics, capabilities?.supports(.lyricsSearch) == true,
                    let jellyfin = connection.jellyfin
                else { return }
                let service = AllstarrService(connection: jellyfin, capabilities: capabilities)
                // Lyrics services are asked beside the library and fill a second group when they answer.
                #if DEBUG
                // `-SongbirdDebugFakeLyricServices`: made-up service hits, to look at the second group on the simulator
                // before the server has the search.
                let fakesServices = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFakeLyricServices")
                #else
                let fakesServices = false
                #endif
                let asksServices = fakesServices || capabilities?.supports(.lyricsSearchServices) == true
                isSearchingLyricServices = asksServices
                awaitsServiceLyrics = asksServices
                // Finding what each song plays is most of the services' time, so a server that can gives the
                // songs first and the rows show while that goes on.
                let asksTwice = fakesServices || capabilities?.supports(.lyricsSearchServicesResolve) == true
                let early: (@MainActor @Sendable (ServiceLyricSearch) -> Void)?
                if asksTwice {
                    early = { [weak self] songs in
                        guard let self else { return }
                        self.receiveEarlyServiceLyrics(songs, request: request)
                    }
                } else {
                    early = nil
                }
                async let fromServices = Self.lyricsAtServices(
                    service, query: query, asks: asksServices, fakes: fakesServices, early: early
                )
                var loaded = try await service.searchLyrics(query)
                remember(lyricAnswer: loaded, for: query, request: request)
                #if DEBUG
                // `-SongbirdDebugLyricLibraryLimit 2` cuts the library's list short, so a screenshot holds both groups;
                // made-up service hits do the same.
                let limit = UserDefaults.standard.integer(forKey: "SongbirdDebugLyricLibraryLimit")
                if limit > 0 || fakesServices { loaded = Array(loaded.prefix(limit > 0 ? limit : 2)) }
                #endif
                try Task.checkCancellation()
                guard generation == request else { return }
                lyricHits = loaded
                lyricArtworkURLs = [:]
                // The services' matches on screen were for the line before this one.
                serviceLyricHits = []
                lyricServicesUnavailable = []
                for hit in loaded {
                    lyricArtworkURLs[hit.id] = Self.lyricArtworkURL(for: hit, baseURL: connection.baseURL)
                }
                // The library's matches are on screen and playable while the services are still answering.
                resultsQuery = query
                isLoading = false
                hasLyricLibraryAnswer = true
                showEarlyServiceLyrics()
                // Without the second answer the first one's songs stay, to be looked up by title and artist.
                let answered = await fromServices
                let found = answered ?? earlyServiceLyrics?.settled
                try Task.checkCancellation()
                guard generation == request else { return }
                awaitsServiceLyrics = false
                // Which of them repeat a library match is the screen's to say: it knows which of those it shows.
                serviceLyricHits = found?.hits ?? []
                lyricServicesUnavailable = found?.unavailable ?? []
                isSearchingLyricServices = false
            } else if let jellyfin = connection.jellyfin, connection.isAllstarr, capabilities?.supports(.search) == true
            {
                let search = AllstarrSearchStream(connection: jellyfin)
                streamedResults = SearchStreamResults(requestID: request)
                snapshotCoalescer = RankedSearchCoalescer(
                    ranksTop: capabilities?.supports(.rankedSearch) == true,
                    keepsTop: { searchIsLink(query) || searchIsSureMatch($0, for: query) }
                ) { [weak self] state in
                    guard let self, self.generation == request else { return }
                    let isOver = state.snapshot?.done == true
                    let shown = self.resultsRequest == request && !isOver ? self.results : nil
                    self.results = state.results.keepingTop(of: shown)
                    self.rankedSnapshot = state.snapshot
                    self.resultsRequest = request
                    self.resultsQuery = query
                    self.isLoading = false
                }
                isSearchingServices = search.streamsServices(for: query, capabilities: capabilities)
                // A link has one answer, which isn't a thin one.
                await search.search(
                    query, limit: 40, capabilities: capabilities, looksTwice: !searchIsLink(query)
                ) { [weak self] update in
                    await self?.receive(update, request: request, query: query)
                }
                try Task.checkCancellation()
                guard generation == request else { return }
                if resultsRequest != request {
                    if streamedResults?.libraryFailed == true {
                        // The search failed: what the last one found stays under the error.
                        hasError = true
                        return
                    }
                    // Nothing was found: the previous search's results must not stand in for this one's.
                    results = nil
                    rankedSnapshot = nil
                }
            } else {
                let loaded = try await connection.musicLibrary.search(query, limit: 40)
                try Task.checkCancellation()
                guard generation == request else { return }
                results = loaded.labelingLibrary(.library(connection: connection.jellyfin, capabilities: capabilities))
                rankedSnapshot = nil
                resultsRequest = request
            }
            resultsQuery = query
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            // What the last search found stays under the error. A line's matches go: they are told by the line, and
            // can't be played for another.
            if isLyrics {
                lyricHits = []
                lyricArtworkURLs = [:]
                serviceLyricHits = []
                lyricServicesUnavailable = []
            }
            hasError = true
        }
    }

    /// Asks the library's stored lyrics beside an All search that reads as a line. It answers in a fraction of a
    /// second and never holds the other results up.
    private func searchLyricsForAll(
        _ query: String, connection: MusicAccountConnection, capabilities: AllstarrCapabilities?, request: UUID
    ) {
        guard Self.asksLyricsForAll(query, connection: connection, capabilities: capabilities),
            let jellyfin = connection.jellyfin
        else {
            allLyricHits = []
            allLyricArtworkURLs = [:]
            awaitsAllLyrics = false
            return
        }
        // This line's answer is already on screen.
        guard lyricAnswers[query] == nil else { return }
        let service = AllstarrService(connection: jellyfin, capabilities: capabilities)
        allLyricsTask = Task { [weak self] in
            let answer = try? await service.searchLyrics(query)
            guard let self, !Task.isCancelled, self.generation == request else { return }
            // An answer that failed isn't kept: the next search for the line asks again.
            if let answer { self.remember(lyricAnswer: answer, for: query, request: request) }
            self.showLyricsForAll(answer ?? [], query: query, baseURL: connection.baseURL)
            self.awaitsAllLyrics = false
        }
        // The top of the tab doesn't wait on a slow answer for long; a late one still takes its place when it comes.
        allLyricsWait = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard let self, self.generation == request else { return }
            self.awaitsAllLyrics = false
        }
    }

    private static func asksLyricsForAll(
        _ query: String, connection: MusicAccountConnection?, capabilities: AllstarrCapabilities?
    ) -> Bool {
        LyricSearchLine.readsAsLine(query) && connection?.capabilities.lyrics == true
            && capabilities?.supports(.lyricsSearch) == true && connection?.jellyfin != nil
    }

    private func showLyricsForAll(_ found: [LyricSearchHit], query: String, baseURL: URL) {
        let shown = LyricSearchLine.allTabSection(found, for: query)
        allLyricHits = shown
        allLyricArtworkURLs = Dictionary(
            shown.map { ($0.id, Self.lyricArtworkURL(for: $0, baseURL: baseURL)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func remember(lyricAnswer: [LyricSearchHit], for query: String, request: UUID) {
        guard generation == request else { return }
        if lyricAnswers.count >= 12 { lyricAnswers.removeAll(keepingCapacity: true) }
        lyricAnswers[query] = lyricAnswer
    }

    private nonisolated static func lyricArtworkURL(for hit: LyricSearchHit, baseURL: URL) -> URL {
        baseURL
            .appending(component: "Items")
            .appending(component: hit.albumId ?? hit.itemId)
            .appending(path: "Images/Primary")
            .appending(queryItems: [
                URLQueryItem(name: "fillWidth", value: "600"),
                URLQueryItem(name: "quality", value: "90"),
            ])
    }

    private func receiveEarlyServiceLyrics(_ early: ServiceLyricSearch, request: UUID) {
        guard generation == request else { return }
        earlyServiceLyrics = early
        showEarlyServiceLyrics()
    }

    private func showEarlyServiceLyrics() {
        guard hasLyricLibraryAnswer, awaitsServiceLyrics, let early = earlyServiceLyrics else { return }
        serviceLyricHits = early.hits
        lyricServicesUnavailable = early.unavailable
        // The songs are all here; each row says it is still being matched, so no placeholder rows follow them.
        if !early.hits.isEmpty { isSearchingLyricServices = false }
    }

    /// What the lyrics services found, or nil when they aren't asked or the search failed: the tab is then as it
    /// was, the library's own matches.
    private nonisolated static func lyricsAtServices(
        _ service: AllstarrService, query: String, asks: Bool, fakes: Bool,
        early: (@MainActor @Sendable (ServiceLyricSearch) -> Void)? = nil
    ) async -> ServiceLyricSearch? {
        guard asks else { return nil }
        do {
            let pause = LyricServiceSearchRule.pause(for: query)
            if pause > .zero { try await Task.sleep(for: pause) }
            #if DEBUG
            if fakes {
                // Two answers as from the server: the songs after a moment, what they play some seconds later
                // (`-SongbirdDebugLyricMatchSeconds 40` keeps the first on screen for a screenshot).
                try await Task.sleep(for: .milliseconds(1_000))
                await early?(ServiceLyricSearch.debugSample(for: query).matching)
                let matching = UserDefaults.standard.integer(forKey: "SongbirdDebugLyricMatchSeconds")
                try await Task.sleep(for: .seconds(matching > 0 ? matching : 3))
                return .debugSample(for: query)
            }
            #endif
            let start = ContinuousClock.now
            if let early, let songs = try? await service.searchLyricsAtServices(query, resolvesTracks: false) {
                trace("first answer: \(songs.hits.count) songs", since: start)
                await early(songs)
                // Nothing found means nothing to match: the second answer would be the same empty list.
                if songs.hits.isEmpty { return songs }
            }
            var found = try await service.searchLyricsAtServices(query)
            trace(
                "whole answer: \(found?.hits.count ?? 0) songs, \(found?.hits.count { $0.track != nil } ?? 0) to play",
                since: start)
            // The server stops looking after a few seconds and says which songs it hadn't finished. Asking again
            // is cheap (it keeps what it found), so the rows fill in over a few answers instead of giving up.
            var asks = 0
            while let answer = found, answer.hasPending, asks < 3 {
                await early?(answer)
                asks += 1
                // The server's own lookups for the last answer may still be finishing.
                try await Task.sleep(for: .seconds(1))
                found = (try? await service.searchLyricsAtServices(query)) ?? answer
                trace(
                    "answer \(asks + 1): \(found?.hits.count { $0.track != nil } ?? 0) to play, \(found?.hits.count(where: \.isMatching) ?? 0) pending",
                    since: start)
            }
            return found?.settled
        } catch {
            return nil
        }
    }

    /// `-SongbirdDebugLyricSearchTrace`: says on stderr how long each of the services' answers took.
    private nonisolated static func trace(_ message: String, since start: ContinuousClock.Instant) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLyricSearchTrace") else { return }
        let elapsed = (ContinuousClock.now - start) / .milliseconds(1)
        FileHandle.standardError.write(Data("LYRICSERVICES \(message) after \(Int(elapsed)) ms\n".utf8))
        #endif
    }

    private func receive(_ update: AllstarrSearchStream.Update, request: UUID, query: String) async {
        guard generation == request, !Task.isCancelled else { return }
        switch update {
        case .library:
            guard snapshotCoalescer?.hasSnapshot != true,
                streamedResults?.receive(update, requestID: request) == true,
                // A library that failed has no answer to show: the services' may still come, and until then the last
                // search's results stay.
                streamedResults?.libraryFailed == false
            else { return }
            results = streamedResults?.results
            rankedSnapshot = nil
            resultsRequest = request
            resultsQuery = query
            isLoading = false
        case .snapshot(let snapshot):
            if snapshotCoalescer?.receive(snapshot) == true, snapshot.done {
                isSearchingServices = false
                // Services and numbers only, never the words searched for.
                let songs = snapshot.matches.map { "\($0.key)=\($0.value.songs ?? 0)" }.sorted()
                searchLog.notice("answered late=\(snapshot.late) songs: \(songs.joined(separator: " "))")
            }
        case .finished:
            await snapshotCoalescer?.finish()
            guard generation == request, !Task.isCancelled else { return }
            isSearchingServices = false
        }
    }
}
