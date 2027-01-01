import DesignSystem
import LyricsKit
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import os

/// What the Search tab saves to its recent searches, the taps it turns away and which services answered, so a missing
/// recent or service can be traced.
let searchLog = AppLog("search")

/// The Search tab's start page and merged library results.
struct SearchView: View {
    @Environment(AccountManager.self) private var accounts

    var body: some View {
        let connection = accounts.currentMusicConnection
        SearchAccountView(
            source: LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection),
            connection: connection,
            capabilities: accounts.currentCapabilities
        )
        .id(accounts.currentAccountId)
    }
}

private struct SearchAccountView: View {
    let source: LibrarySourceID
    let connection: MusicAccountConnection?
    let capabilities: AllstarrCapabilities?
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(BrowseRouter.self) private var router
    @AppStorage private var recentJSON: String
    @State private var query = ""
    @State private var filter = SearchFilter.all
    @State private var narrowing = SearchNarrowing()
    @State private var isSearchPresented = false
    @State private var retryID = 0
    @State private var model = SearchModel()
    @State private var shelves = SearchStartShelves.shared
    @State private var pendingAction: SearchRecent?
    @State private var actionRetryID = 0
    @State private var failedAction: SearchRecent?
    @State private var showsActionError = false
    @State private var lyricAction: LyricPlaybackAction?
    @State private var failedLyricAction: LyricPlaybackAction?
    @State private var lyricSeek = LyricPlaybackSeek()

    init(source: LibrarySourceID, connection: MusicAccountConnection?, capabilities: AllstarrCapabilities?) {
        self.source = source
        self.connection = connection
        self.capabilities = capabilities
        _recentJSON = AppStorage(wrappedValue: "[]", "search.recent.\(source.accountID?.uuidString ?? "none")")
        #if DEBUG
        if let route = UITestSupport.route, route.name == "search-results" || route.name == "search-lyrics" {
            _query = State(initialValue: route.query)
            // `-SongbirdDebugSearchFilter Songs` (or Albums, Artists) opens that tab for screenshots.
            let requested = UserDefaults.standard.string(forKey: "SongbirdDebugSearchFilter").flatMap(
                SearchFilter.init(rawValue:))
            _filter = State(initialValue: route.name == "search-lyrics" ? .lyrics : requested ?? .all)
            // `-SongbirdDebugSearchWords "<words>"` opens the filter with these words in it (none with ""), and
            // `-SongbirdDebugSearchSource "<name>"` with this service chosen, or the library with `library`.
            let words = UserDefaults.standard.string(forKey: "SongbirdDebugSearchWords")
            let source = UserDefaults.standard.string(forKey: "SongbirdDebugSearchSource")
            if words != nil || source != nil {
                _narrowing = State(
                    initialValue: SearchNarrowing(
                        isOpen: true, words: words ?? "",
                        place: source.map {
                            $0 == "library" ? .library() : .service(named: $0, sourceIDs: [$0.lowercased()])
                        }))
            }
        }
        #endif
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var recent: [SearchRecent] { SearchRecent.decode(recentJSON) }
    /// Lyrics are searched on the server, so offline the chip and the prompt's "lyrics" go: offline a search looks
    /// through the songs on this iPhone, and the Lyrics chip only ended in an error.
    private var supportsLyricsSearch: Bool {
        MusicFeatureVisibility(music: connection?.capabilities ?? MusicServerCapabilities(), allstarr: capabilities)
            .showsLyricSearch
            && !OfflinePages.isOffline(accounts: accounts)
    }
    private var isLyrics: Bool { supportsLyricsSearch && filter == .lyrics }
    private var results: SearchResults? {
        model.source == source && searchResultsCanStay(from: model.resultsQuery, for: term) ? model.results : nil
    }
    /// The chosen place's own results, once they are for the words on screen.
    private var placeAnswer: SearchPlaceAnswer? {
        guard let answer = model.placeAnswer, answer.source == source, answer.query == term,
            answer.place == narrowing.place
        else { return nil }
        return answer
    }
    /// The chosen place with every id its service has answered by so far.
    private var searchedPlace: SearchPlace? {
        guard let place = narrowing.place, !isLyrics else { return nil }
        guard model.source == source, model.query == term, let snapshot = model.rankedSnapshot else { return place }
        return place.joining(
            SearchPlace.places(
                of: snapshot.items, sources: snapshot.sources, matches: snapshot.matches,
                library: capabilities?.library?.provider))
    }
    /// The last suggestions found for what is being typed. A keystroke with none keeps the row as it was, so the
    /// results under it don't jump up and down while typing. The row goes when the field is cleared or nothing was found.
    @State private var shownCompletions: [String] = []
    private var completions: [String] {
        SearchCompletions.completions(
            for: term,
            recents: recent.filter { $0.kind == .query }.map(\.title),
            names: SearchCompletions.names(in: results?.merged ?? [])
        )
    }
    private var foundNothing: Bool {
        model.source == source && model.query == term && !model.isLoading && !model.isSearchingServices
            && !model.hasError && results?.merged.isEmpty != false && completions.isEmpty
    }
    /// The start page's picks from the library, once they are this account's.
    private var startShelves: SearchStartShelves? { shelves.scopeKey == source ? shelves : nil }
    private var browseShelves: SearchStartShelves? {
        guard let startShelves, startShelves.knowsBrowse, !OfflinePages.isOffline(accounts: accounts) else {
            return nil
        }
        return startShelves
    }
    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    var body: some View {
        Group {
            if term.isEmpty {
                SearchStartContent(
                    recent: recent,
                    // A decade's albums and a genre's songs come from the server.
                    decades: browseShelves?.decades ?? [],
                    genres: browseShelves?.genres ?? [],
                    albums: startShelves?.albums ?? [],
                    artists: startShelves?.artists ?? [],
                    supportsLyricsSearch: supportsLyricsSearch,
                    clear: { recentJSON = "[]" },
                    openRecent: openRecent,
                    openDecade: { router.show($0) },
                    openGenre: { router.show($0) },
                    openGenres: { router.show(LibraryListPage.genres) },
                    openLyrics: {
                        filter = .lyrics
                        isSearchPresented = true
                    },
                    showsTitle: query.isEmpty,
                    supportsLinks: accounts.currentCapabilities?.supports(.searchLinks) == true
                        && !OfflinePages.isOffline(accounts: accounts),
                    pasteLink: { link in
                        filter = .all
                        query = link
                        isSearchPresented = true
                    }
                )
            } else {
                SearchResultsContent(
                    query: term,
                    results: results,
                    isLoading: model.isLoading || model.source != source || model.query != term
                        || model.isLyrics != isLyrics,
                    hasError: model.source == source && model.query == term && model.hasError,
                    supportsLyricsSearch: supportsLyricsSearch,
                    filter: $filter,
                    narrowing: $narrowing,
                    playingID: pendingAction?.identity,
                    open: open,
                    play: { beginPlayback(.init(hit: $0)) },
                    retry: { retryID += 1 },
                    openTop: openTop,
                    // The last line's matches stay while the next is typed and searched (the list shows them dimmed);
                    // dropping them for the moment between a keystroke and its search blanked the page.
                    lyricHits: model.source == source && model.isLyrics ? model.lyricHits : [],
                    lyricArtworkURLs: model.source == source ? model.lyricArtworkURLs : [:],
                    allLyrics: model.source == source && !model.isLyrics ? model.allLyricHits : [],
                    allLyricArtworkURLs: model.source == source ? model.allLyricArtworkURLs : [:],
                    awaitsAllLyrics: model.source == source && model.query == term && !model.isLyrics
                        && model.awaitsAllLyrics,
                    lyricPlayingID: lyricAction?.hit.id,
                    playLyric: beginLyricPlayback,
                    serviceLyrics: ServiceLyricGroup(
                        hits: model.source == source && model.isLyrics ? model.serviceLyricHits : [],
                        isSearching: model.source == source && model.query == term && model.isLyrics
                            && model.isSearchingLyricServices,
                        unavailable: model.source == source && model.query == term
                            ? model.lyricServicesUnavailable : [],
                        play: playServiceLyric, find: findServiceLyric
                    ),
                    isSearchingServices: model.source == source && model.query == term && model.isSearchingServices,
                    rankedSnapshot: model.source == source && model.query == term ? model.rankedSnapshot : nil,
                    placeAnswer: placeAnswer,
                    isSearchingPlace: narrowing.place != nil && model.isSearchingPlace,
                    libraryProvider: connection?.isAllstarr == true ? capabilities?.library?.provider : nil,
                    completions: shownCompletions,
                    complete: { completion in
                        query = completion
                        remember(.init(query: completion))
                    },
                    searchEverywhere: { words in
                        dismissKeyboard()
                        query = words
                        remember(.init(query: words))
                    }
                )
                // The row over the field folds away while something is typed. Words brought from another page leave it
                // standing, and without the title it was an empty band.
                .modifier(RootTabTitle(title: "Search", staysInBar: true))
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(query.isEmpty ? String(localized: "Search") : "")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        // Always shown: left to hide as the results scroll, the field was gone when it was looked for, and pulling
        // the results down to bring it back left them stuck part of the way.
        .searchable(
            text: $query,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: supportsLyricsSearch
                ? String(localized: "Songs, artists, albums, lyrics") : String(localized: "Songs, artists, albums")
        )
        // The keyboard's own word suggestions, which the search field left out.
        .autocorrectionDisabled(false)
        .onChange(of: completions) { _, completions in
            if !completions.isEmpty { shownCompletions = completions }
        }
        .onChange(of: term.isEmpty || foundNothing) { _, isEmpty in
            if isEmpty { shownCompletions = [] }
        }
        // The filter is about the results it was typed for: another search empties it, and without a search there is
        // nothing left to filter.
        .onChange(of: term) { _, term in
            if term.isEmpty { narrowing = SearchNarrowing() } else { narrowing.clear() }
        }
        .onSubmit(of: .search) {
            guard !term.isEmpty else { return }
            remember(.init(query: term))
        }
        #if DEBUG
        .task {
            // `-SongbirdDebugRetype "<text>"`: types the text over the route's own some seconds in, a few letters at
            // a time like a finger, to look at how results change from one search to the next.
            guard let text = UserDefaults.standard.string(forKey: "SongbirdDebugRetype"), !text.isEmpty else { return }
            try? await Task.sleep(
                for: .seconds(
                    UserDefaults.standard.integer(forKey: "SongbirdDebugRetypeAfter").clamped(to: 1...60, or: 9)))
            for end in stride(from: 3, through: text.count, by: 3) + [text.count] {
                query = String(text.prefix(end))
                try? await Task.sleep(for: .milliseconds(140))
            }
        }
        .task(id: capabilities) {
            await SearchAudit.runIfAsked(source: source, connection: connection, capabilities: capabilities)
            await SiriAudit.runIfAsked(isSignedIn: connection != nil)
        }
        #endif
        .task(id: StartRequest(source: source, isOffline: OfflinePages.isOffline(accounts: accounts))) {
            // The start page's genres, albums and artists: drawn once for this account and its music libraries, and
            // asked for as soon as a server that was gone is back.
            guard let connection, source == currentSource, !OfflinePages.isOffline(accounts: accounts) else { return }
            async let places: Void = placeRecentSongs()
            await shelves.load(library: connection.musicLibrary, scopeKey: source)
            await places
        }
        .task(
            id: SearchRequest(
                source: source, query: term, isLyrics: isLyrics, capabilities: capabilities,
                isOffline: OfflinePages.isOffline(accounts: accounts), retryID: retryID)
        ) {
            await model.search(
                query: term, source: source, connection: connection, isLyrics: isLyrics, capabilities: capabilities)
            #if DEBUG
            if !Task.isCancelled, let route = UITestSupport.route,
                route.name == "search" || route.name == "search-results" || route.name == "search-lyrics"
            {
                UITestRouteSession.shared.loaded(route.name)
            }
            #endif
        }
        .task(
            id: SearchPlaceRequest(
                search: SearchRequest(
                    source: source, query: term, isLyrics: isLyrics, capabilities: capabilities,
                    isOffline: OfflinePages.isOffline(accounts: accounts), retryID: retryID),
                place: searchedPlace, sourceIDs: searchedPlace?.sourceIDs ?? [])
        ) {
            await model.search(
                in: searchedPlace, query: term, source: source, connection: connection, capabilities: capabilities)
        }
        .task(id: SearchActionRequest(source: source, action: pendingAction, retryID: actionRetryID)) {
            guard let action = pendingAction else { return }
            await perform(action, requestID: actionRetryID)
        }
        .task(id: LyricPlaybackRequest(source: source, action: lyricAction)) {
            guard let action = lyricAction else { return }
            await performLyricPlayback(action)
        }
        .onChange(of: source) {
            lyricAction = nil
            lyricSeek.cancel()
            failedLyricAction = nil
            showsActionError = false
            narrowing.clear()
        }
        .onDisappear {
            lyricAction = nil
        }
        .onChange(of: supportsLyricsSearch) {
            if !supportsLyricsSearch && filter == .lyrics { filter = .all }
        }
        // Words handed over by another page: back to the tab's first page, with them typed in. Like typed words, they
        // join the recent searches only when they are submitted.
        .onChange(of: SearchHandoff.shared.asks, initial: true) {
            guard let ask = SearchHandoff.shared.take() else { return }
            router.path = []
            // The chips finish what was typed before, and would stay until there are some for these words.
            if query != ask.query { shownCompletions = [] }
            // Also when the words are the ones searched before, which change nothing by themselves.
            narrowing = SearchNarrowing()
            filter = ask.filter
            query = ask.query
        }
        .alert("Couldn't open this result", isPresented: $showsActionError) {
            Button("Try Again") {
                if let failedLyricAction {
                    lyricAction = LyricPlaybackAction(
                        hit: failedLyricAction.hit, version: failedLyricAction.version,
                        query: failedLyricAction.query, fromLine: failedLyricAction.fromLine
                    )
                } else {
                    pendingAction = failedAction
                    actionRetryID += 1
                }
            }
            .accessibilityLabel("Try opening this result again")
            Button("Cancel", role: .cancel) {
                failedAction = nil
                failedLyricAction = nil
            }
            .accessibilityLabel("Cancel opening this result")
        } message: {
            Text("Check your connection and try again.")
        }
        .tint(SongbirdColor.accent)
    }

    /// Looks up the artist and album of recent songs saved without them, once: their menus had no way to either.
    private func placeRecentSongs() async {
        guard let connection, !OfflinePages.isOffline(accounts: accounts) else { return }
        for entry in recent where entry.lacksPlace {
            guard let song = try? await connection.musicLibrary.songDetail(id: entry.id).song, !Task.isCancelled,
                source.accountID != nil, source.accountID == accounts.currentAccountId
            else { continue }
            recentJSON = SearchRecent.encode(
                recent.map { $0.identity == entry.identity ? $0.placed(by: song.track) : $0 })
        }
    }

    private func remember(_ entry: SearchRecent) {
        guard source.accountID != nil, source.accountID == accounts.currentAccountId else {
            searchLog.notice("recent not saved: another account's page kind=\(entry.kind.rawValue)")
            return
        }
        let saved = [entry] + recent.filter { $0.identity != entry.identity }
        recentJSON = SearchRecent.encode(saved)
        searchLog.notice(
            "recent saved kind=\(entry.kind.rawValue) count=\(SearchRecent.decode(recentJSON).count)"
        )
    }

    private func openRecent(_ entry: SearchRecent) {
        lyricAction = nil
        lyricSeek.cancel()
        pendingAction = nil
        remember(entry)
        if entry.kind == .query {
            query = entry.title
            filter = .all
            retryID += 1
        } else if entry.kind == .song {
            beginPlayback(entry)
        } else {
            navigate(entry.hit)
        }
    }

    /// Puts the keyboard away and leaves the search as typed: a song that starts playing left it up over the
    /// results.
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func open(_ hit: SearchHit) {
        guard source.accountID == accounts.currentAccountId, model.source == source else {
            searchLog.notice("result tap ignored: results belong to another library id=\(hit.id)")
            return
        }
        dismissKeyboard()
        pendingAction = nil
        lyricAction = nil
        lyricSeek.cancel()
        remember(.init(hit: hit))
        if case .song(let song) = hit {
            // The song alone, in place of the one playing; the other results are other guesses at the search, not
            // what should play next.
            player.playNow(song.track, context: QueueContext(kind: .search, title: model.resultsQuery))
        } else {
            navigate(hit)
        }
    }

    /// The top card opens what it shows: a song's card its album, as an album's or an artist's opens that page. It has
    /// a Play button of its own, and a tap beside it played the song all the same. A song that names no album plays.
    private func openTop(_ hit: SearchHit) {
        guard case .song(let song) = hit, let albumID = song.track.albumId else { return open(hit) }
        guard source.accountID == accounts.currentAccountId, model.source == source else { return }
        dismissKeyboard()
        remember(.init(hit: hit))
        router.show(
            AlbumSummary(
                id: albumID, title: song.track.album ?? "", artist: song.track.artist,
                artworkURL: song.track.artworkURL))
    }

    private func navigate(_ hit: SearchHit?) {
        guard source.accountID == accounts.currentAccountId, let hit else { return }
        if connection?.isAllstarr == true,
            let origin = placeAnswer?.results.sources[hit.id] ?? model.results?.sources[hit.id]
        {
            switch hit {
            case .album, .artist:
                router.show(SearchDetailDestination(hit: hit, origin: origin, source: source))
                return
            case .song, .playlist: break
            }
        }
        switch hit {
        case .album(let album): router.show(album)
        case .artist(let artist): router.show(artist)
        case .playlist(let playlist): router.show(playlist)
        case .song: break
        }
    }

    private func beginPlayback(_ entry: SearchRecent) {
        guard source.accountID == accounts.currentAccountId else {
            searchLog.notice("play tap ignored: another account's page id=\(entry.id)")
            return
        }
        dismissKeyboard()
        lyricAction = nil
        lyricSeek.cancel()
        failedLyricAction = nil
        if let hit = results?.merged.first(where: { $0.id == entry.identity }), case .song = hit {
            open(hit)
            return
        }
        remember(entry)
        pendingAction = entry
        actionRetryID += 1
    }

    private func beginLyricPlayback(_ hit: LyricSearchHit, version: LibraryTrack?, fromLine: Bool) {
        // From the Lyrics tab's own matches, or from the All tab's Lyrics section.
        let isListed =
            model.isLyrics
            ? model.resultsQuery == term && model.lyricHits.contains(where: { $0.id == hit.id })
            : model.allLyricHits.contains(where: { $0.id == hit.id })
        guard source == currentSource, model.source == source, isListed else { return }
        dismissKeyboard()
        pendingAction = nil
        lyricSeek.cancel()
        failedAction = nil
        failedLyricAction = nil
        remember(.init(query: term))
        lyricAction = LyricPlaybackAction(hit: hit, version: version, query: term, fromLine: fromLine)
    }

    /// Plays a song a lyrics service found like any streamed search result, from its matched line when the line was
    /// found in the song's lyrics.
    private func playServiceLyric(_ hit: ServiceLyricHit, fromLineAt startMs: Int64?) {
        guard source == currentSource, model.source == source, model.isLyrics, let track = hit.track,
            model.serviceLyricHits.contains(where: { $0.id == hit.id })
        else { return }
        dismissKeyboard()
        pendingAction = nil
        lyricAction = nil
        lyricSeek.cancel()
        failedAction = nil
        failedLyricAction = nil
        remember(.init(query: term))
        player.playNow(track, context: QueueContext(kind: .search, title: term))
        if let startMs, let entryID = player.queue.current?.id {
            lyricSeek.start(
                player: player, accounts: accounts, source: source,
                entryID: entryID, seconds: max(0, Double(startMs) / 1_000)
            )
        }
        #if DEBUG
        // `-SongbirdDebugServiceLyricLine`: says on stderr where the song is eight seconds later.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugServiceLyricLine") {
            let asked = startMs.map { String(format: "%.1f s", Double($0) / 1_000) } ?? "the start"
            Task {
                try? await Task.sleep(for: .seconds(8))
                let line =
                    "SERVICELINE playing \(player.currentTrack?.title ?? "-") at "
                    + String(format: "%.1f s", player.position) + ", asked \(asked)\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
        #endif
    }

    /// A hit that nothing playable was matched to: the ordinary search looks for it by title and artist.
    private func findServiceLyric(_ hit: ServiceLyricHit) {
        filter = .all
        query = "\(hit.title) \(hit.artist)"
    }

    private func performLyricPlayback(_ action: LyricPlaybackAction) async {
        defer {
            if lyricAction?.id == action.id { lyricAction = nil }
        }
        let requestToken = player.beginPlaybackRequest()
        do {
            guard let connection else { throw URLError(.notConnectedToInternet) }
            let song: LibraryTrack
            var startMs = action.fromLine ? action.hit.startMs : nil
            if let version = action.version {
                song = version
                // Another version can have the line somewhere else.
                if startMs != nil { startMs = await lineStart(of: action.hit, in: version, connection) ?? startMs }
            } else {
                song = try await connection.musicLibrary.songDetail(id: action.hit.itemId).song
            }
            try Task.checkCancellation()
            guard source == currentSource, lyricAction?.id == action.id, player.playbackRequestToken == requestToken
            else { return }
            player.playNow(song.track, context: QueueContext(kind: .search, title: action.query))
            if let startMs, let entryID = player.queue.current?.id {
                lyricSeek.start(
                    player: player, accounts: accounts, source: source,
                    entryID: entryID, seconds: max(0, Double(startMs) / 1_000)
                )
            }
        } catch {
            guard !Task.isCancelled, source == currentSource, lyricAction?.id == action.id,
                player.playbackRequestToken == requestToken
            else { return }
            failedLyricAction = action
            showsActionError = true
        }
    }

    /// Where a lyric match's line is sung in another version of its song, by that version's own lyrics. Nil when they
    /// don't have it, or aren't there within two seconds.
    private func lineStart(
        of hit: LyricSearchHit, in version: LibraryTrack, _ connection: MusicAccountConnection
    ) async -> Int64? {
        var unplaced = hit
        unplaced.startMs = nil
        unplaced.synced = nil
        let library = connection.musicLibrary
        let rich = accounts.currentCapabilities?.supports(.lyricsRich) == true
        let lyrics = await withTaskGroup(of: Lyrics?.self) { group in
            group.addTask { try? await library.lyrics(itemId: version.id, allstarrRich: rich) }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next()
            group.cancelAll()
            return first ?? nil
        }
        return LyricSearchLine.startMs(for: unplaced, in: lyrics)
    }

    private func perform(_ action: SearchRecent, requestID: Int) async {
        defer {
            if !Task.isCancelled && pendingAction == action && actionRetryID == requestID { pendingAction = nil }
        }
        // Taken before the songs load, so something else started meanwhile stays: a slow result replaced it.
        let requestToken = player.beginPlaybackRequest()
        do {
            try Task.checkCancellation()
            let tracks: [PlayableTrack]
            let context: QueueContext
            if OfflinePages.isOffline(accountID: source.accountID) {
                (tracks, context) = try onPhone(action)
            } else {
                (tracks, context) = try await onServer(action)
            }
            try Task.checkCancellation()
            guard source.accountID == accounts.currentAccountId,
                pendingAction == action, actionRetryID == requestID, player.playbackRequestToken == requestToken
            else { return }
            guard let first = tracks.first else { throw URLError(.resourceUnavailable) }
            if action.kind == .song {
                player.playNow(first, context: context)
            } else {
                player.play(tracks, startingAt: 0, context: context, requestToken: requestToken)
            }
        } catch {
            guard !Task.isCancelled, source.accountID == accounts.currentAccountId,
                pendingAction == action, actionRetryID == requestID, player.playbackRequestToken == requestToken
            else { return }
            failedAction = action
            showsActionError = true
        }
    }

    /// What a result plays from the songs on this iPhone. Offline the results come from them, but playing one still
    /// asked the server for it and failed.
    private func onPhone(_ action: SearchRecent) throws -> ([PlayableTrack], QueueContext) {
        let library = OnPhoneLibrary.shared
        let accountID = source.accountID
        switch action.kind {
        case .song:
            guard let song = library.tracks(accountID: accountID).first(where: { $0.id == action.id }) else {
                throw URLError(.notConnectedToInternet)
            }
            return ([song], QueueContext(kind: .search, title: action.title))
        case .album:
            guard let album = library.album(id: action.id, accountID: accountID) else {
                throw URLError(.notConnectedToInternet)
            }
            return (
                album.tracks.map(\.track), QueueContext(kind: .album, id: album.id, title: album.summary.title)
            )
        case .artist:
            let artist = ArtistSummary(id: action.id, name: action.title)
            let songs = library.songs(by: artist, accountID: accountID)
            guard !songs.isEmpty else { throw URLError(.notConnectedToInternet) }
            return (songs, QueueContext(kind: .artist, id: artist.id, title: artist.name))
        case .playlist:
            guard let playlist = library.playlist(id: action.id, summary: nil, accountID: accountID) else {
                throw URLError(.notConnectedToInternet)
            }
            return (
                playlist.entries.map(\.song.track),
                QueueContext(kind: .playlist, id: playlist.summary.id, title: playlist.summary.name)
            )
        case .query: throw URLError(.resourceUnavailable)
        }
    }

    private func onServer(_ action: SearchRecent) async throws -> ([PlayableTrack], QueueContext) {
        guard let connection else { throw URLError(.notConnectedToInternet) }
        let library = connection.musicLibrary
        switch action.kind {
        case .song:
            let song = try await library.songDetail(id: action.id).song.track
            return ([song], QueueContext(kind: .search, title: action.title))
        case .album:
            let album = try await library.album(id: action.id)
            return (
                album.tracks.map(\.track), QueueContext(kind: .album, id: album.id, title: album.summary.title)
            )
        case .artist:
            let artist = try await library.artist(id: action.id)
            return (
                artist.topSongs.map(\.track),
                QueueContext(kind: .artist, id: artist.summary.id, title: artist.summary.name)
            )
        case .playlist:
            let playlist = try await library.playlist(id: action.id)
            return (
                playlist.entries.map(\.song.track),
                QueueContext(kind: .playlist, id: playlist.summary.id, title: playlist.summary.name)
            )
        case .query: throw URLError(.resourceUnavailable)
        }
    }
}

private struct SearchRequest: Hashable {
    let source: LibrarySourceID
    let query: String
    let isLyrics: Bool
    let capabilities: AllstarrCapabilities?
    /// Offline only this iPhone is searched, so the same words are looked for again when the server is back.
    let isOffline: Bool
    let retryID: Int
}

private struct StartRequest: Hashable {
    let source: LibrarySourceID
    let isOffline: Bool
}

private struct SearchPlaceRequest: Hashable {
    let search: SearchRequest
    let place: SearchPlace?
    /// Two places are the same by their service alone; one more id is a reason to ask again.
    let sourceIDs: Set<String>
}

private struct LyricPlaybackAction: Hashable {
    let id = UUID()
    let hit: LyricSearchHit
    /// What plays in place of the match's own song (`searchVersion`).
    let version: LibraryTrack?
    let query: String
    let fromLine: Bool
}

private struct LyricPlaybackRequest: Hashable {
    let source: LibrarySourceID
    let action: LyricPlaybackAction?
}

@MainActor
private final class LyricPlaybackSeek {
    private struct Request {
        let id = UUID()
        let player: PlayerController
        let accounts: AccountManager
        let source: LibrarySourceID
        let entryID: UUID
        let seconds: TimeInterval
    }

    private enum Step { case wait, seek, cancel }
    private var request: Request?

    func start(
        player: PlayerController, accounts: AccountManager, source: LibrarySourceID, entryID: UUID,
        seconds: TimeInterval
    ) {
        let request = Request(player: player, accounts: accounts, source: source, entryID: entryID, seconds: seconds)
        self.request = request
        observe(id: request.id)
    }

    func cancel() { request = nil }

    private func observe(id: UUID) {
        guard let request, request.id == id else { return }
        let step = withObservationTracking {
            let source = LibrarySourceID(
                accountID: request.accounts.currentAccountId, musicConnection: request.accounts.currentMusicConnection
            )
            guard request.source == source, request.player.queue.current?.id == request.entryID else {
                return Step.cancel
            }
            switch request.player.status {
            case .playing: return Step.seek
            case .failed, .idle: return Step.cancel
            case .loading, .buffering, .paused: return Step.wait
            }
        } onChange: {
            // Retain the pending seek through navigation until playback starts or its queue changes.
            Task { @MainActor in self.observe(id: id) }
        }
        switch step {
        case .wait: break
        case .cancel: cancel()
        case .seek:
            cancel()
            request.player.seek(to: request.seconds)
        }
    }
}

private struct SearchActionRequest: Hashable {
    let source: LibrarySourceID
    let action: SearchRecent?
    let retryID: Int
}

#if DEBUG
extension Int {
    fileprivate func clamped(to range: ClosedRange<Int>, or fallback: Int) -> Int {
        self == 0 ? fallback : Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
#endif
