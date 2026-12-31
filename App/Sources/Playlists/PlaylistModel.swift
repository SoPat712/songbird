import Foundation
import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct PlaylistDisplayRow: Identifiable, Equatable, Sendable {
    let entry: PlaylistDetail.Entry
    private(set) var index: Int
    let subtitle: String
    let duration: String
    let accessibilityLabel: String
    var id: String { entry.id }

    init(entry: PlaylistDetail.Entry, index: Int) {
        self.entry = entry
        self.index = index
        let song = entry.song
        // A song the server names no album for leaves it out, rather than saying "Unknown album".
        let album = MediaTitleFormatting.knownAlbum(song.track.album)
        subtitle = [MediaTitleFormatting.artist(song.track.artist), album].compactMap { $0 }.joined(separator: " · ")
        duration = PlaylistFormatting.duration(song.track.duration)
        let explicit =
            song.isExplicit == true
            ? String(
                localized: ", Explicit", comment: "Suffix marking an explicit song in its accessibility description.")
            : ""
        accessibilityLabel =
            ([
                "\(MediaTitleFormatting.song(song.track.title))\(explicit)",
                MediaTitleFormatting.artist(song.track.artist), album, duration,
            ]
            .compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: ", ")
    }

    /// The same row in another place.
    func moved(to index: Int) -> PlaylistDisplayRow {
        var row = self
        row.index = index
        return row
    }
}

private struct PlaylistScreenSnapshot: Codable, Sendable {
    let detail: CachedPlaylistDetail
    let dates: [String: Date]
    let updatedDate: Date?
    let nextStartIndex: Int
    let total: Int
}

@MainActor
@Observable
final class PlaylistModel {
    private(set) var detail: PlaylistDetail?
    private(set) var rows: [PlaylistDisplayRow] = []
    private(set) var displayedTracks: [PlayableTrack] = []
    /// The genres of the songs, and which of them are chosen.
    private(set) var genres = GenreFilter()
    /// The rows and songs of the chosen genres, in the order the playlist is shown in; nil while none is chosen.
    private var chosen: (rows: [PlaylistDisplayRow], tracks: [PlayableTrack])?
    /// Reads the rest of a long playlist for the chosen genres.
    private var genreTask: Task<Void, Never>?
    private(set) var updatedDate: Date?
    private(set) var headerSubtitle: String?
    private(set) var coverURLs: [URL] = []
    private(set) var sort = PlaylistSortPreference()
    private(set) var hasRestoredSort = false
    private(set) var isPreparingSort = false
    private(set) var isLoading = true
    /// The playlist on screen is being asked for again behind its rows, which stay as they are until it answers.
    private(set) var isReloadingInPlace = false
    private(set) var hasError = false
    private(set) var isSaving = false
    private(set) var nextStartIndex = 0
    private(set) var total = 0
    /// The songs came from the server, from the first to the one before `nextStartIndex`. False for a saved copy, which
    /// may be the playlist's end only, and while its end is shown ahead of the rest.
    private var hasLoaded = false
    var showsEditError = false
    var showsDeleteError = false
    var showsSortError = false
    /// The chosen order needed songs that couldn't be loaded, so the list went back to the order it was in.
    var showsSortFailure = false
    /// The rest of the songs couldn't be loaded for a chosen genre, so the list shows all it has again.
    var showsGenreFailure = false

    /// The order `rows` are in, which `sort` runs ahead of while the songs an order needs are loading.
    @ObservationIgnored private var rowSort = PlaylistSortPreference()
    @ObservationIgnored private var entries = PlaylistEntryCollection()
    @ObservationIgnored private var library: (any MusicLibraryClient)?
    @ObservationIgnored private var cacheAccountID: UUID?
    @ObservationIgnored private var cacheItemID: String?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var pageRequest = UUID()
    @ObservationIgnored private var sortTask: Task<Void, Never>?
    @ObservationIgnored private var preferenceTask: Task<Void, Never>?
    @ObservationIgnored private var reloads = ReloadThrottle<LoadKey>()

    /// How much of the playlist is here, for adding only songs it doesn't have.
    var pageSongs: PlaylistPageSongs {
        PlaylistPageSongs(entries: detail?.entries ?? [], isLoaded: hasLoaded, hasLastPage: nextStartIndex >= total)
    }

    #if DEBUG
    /// `-SongbirdDebugPlaylistRows N`: shows a playlist's songs over again up to N rows, so a short test playlist
    /// stands in for a long one when the page is measured.
    private static let debugRowCount = UserDefaults.standard.integer(forKey: "SongbirdDebugPlaylistRows")

    nonisolated private static func repeated(
        _ entries: [PlaylistDetail.Entry], upTo count: Int
    ) -> [PlaylistDetail.Entry] {
        guard count > entries.count, !entries.isEmpty else { return entries }
        return (0..<count).map { index in
            let entry = entries[index % entries.count]
            return index < entries.count ? entry : PlaylistDetail.Entry(id: "\(entry.id)#\(index)", song: entry.song)
        }
    }
    #endif

    private struct LoadKey: Hashable, Sendable {
        let id: String
        let source: LibrarySourceID
    }

    isolated deinit {
        pageTask?.cancel()
        sortTask?.cancel()
        genreTask?.cancel()
    }

    /// What the page shows and plays: all songs, or those of the chosen genres.
    var shownRows: [PlaylistDisplayRow] { chosen?.rows ?? rows }
    var shownTracks: [PlayableTrack] { chosen?.tracks ?? displayedTracks }

    /// Songs of the chosen genres may still come. Until then they aren't played or saved as if they were all.
    var isLoadingChosenGenres: Bool {
        genres.isOn && (genreTask != nil || (isLoading && !hasAllSongs))
    }

    /// Of a saved copy that is the playlist's end only, `nextStartIndex` says nothing is left to load.
    private var hasAllSongs: Bool {
        nextStartIndex >= total && (hasLoaded || (detail?.entries.count ?? 0) >= total)
    }

    func clear() {
        cancelPaging()
        reloads.reset()
        generation = UUID()
        library = nil
        detail = nil
        rows = []
        displayedTracks = []
        genres = GenreFilter()
        chosen = nil
        entries = PlaylistEntryCollection()
        updatedDate = nil
        headerSubtitle = nil
        coverURLs = []
        hasRestoredSort = false
        isPreparingSort = false
        isLoading = false
        isReloadingInPlace = false
        isSaving = false
        hasError = false
        showsEditError = false
        showsDeleteError = false
        showsSortError = false
        showsSortFailure = false
        showsGenreFailure = false
        nextStartIndex = 0
        total = 0
        hasLoaded = false
    }

    /// Whether this playlist finished loading for `source` under a minute ago with no songs added since,
    /// so showing it again needn't fetch it again.
    func isFresh(id: String, source: LibrarySourceID) -> Bool {
        detail != nil && !hasError && !isLoading
            && reloads.isFresh(LoadKey(id: id, source: source), changedAt: PlaylistChanges.lastChange(id))
    }

    func load(id: String, connection: MusicAccountConnection?, accountID: UUID?) async {
        cancelPaging()
        let started = ContinuousClock.now
        let request = UUID()
        generation = request
        let samePlaylist = cacheAccountID == accountID && cacheItemID == id
        if !samePlaylist {
            clear()
            generation = request
        }
        // The order the playlist is on screen in, when this is a reload of it. Such a reload stays out of sight:
        // the rows keep their order and stay playable while it is asked again, nothing is redrawn when it comes
        // back the same, and a failure leaves the page as it was.
        let shownSort =
            samePlaylist && detail != nil && !rows.isEmpty && !hasError && hasRestoredSort && !isPreparingSort
            ? sort : nil
        library = connection.map { $0.musicLibrary }
        cacheAccountID = accountID
        cacheItemID = id
        hasError = false
        isLoading = true
        isReloadingInPlace = shownSort != nil
        isSaving = false
        defer {
            if generation == request {
                isLoading = false
                isReloadingInPlace = false
                isPreparingSort = false
                if hasError, genres.isOn, !hasAllSongs { giveUpOnGenres() }
                loadRestForGenres()
            }
        }
        await preferenceTask?.value
        let restored: PlaylistSortPreference
        do { restored = try await PlaylistSortStore.shared.preference(accountID: accountID, playlistID: id) } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
            return
        }
        guard generation == request, !Task.isCancelled else { return }
        sort = restored
        hasRestoredSort = true
        let reloadsInPlace = shownSort == restored
        isReloadingInPlace = reloadsInPlace
        isPreparingSort = !sort.isDefault && !reloadsInPlace
        if detail == nil, sort.isDefault, let accountID,
            let cached = await ResponseCache.shared.load(
                PlaylistScreenSnapshot.self, accountID: accountID, key: "playlist-screen:\(id)")
        {
            let prepared = await Task.detached(priority: .userInitiated) {
                (
                    PlaylistDetail(snapshot: cached.detail),
                    PlaylistEntryCollection(
                        entries: cached.detail.entries.map { PlaylistDetail.Entry(snapshot: $0) },
                        dateAddedByEntryID: cached.dates
                    )
                )
            }.value
            guard generation == request, !Task.isCancelled else { return }
            detail = prepared.0
            entries = prepared.1
            nextStartIndex = cached.nextStartIndex
            total = cached.total
            updatedDate = cached.updatedDate
            await prepareRows(request: request, pageID: pageRequest, updateHeader: true)
        } else if detail == nil, sort.showsEndFirst, let accountID,
            let cached = await ResponseCache.shared.load(
                PlaylistScreenSnapshot.self, accountID: accountID, key: Self.endCacheKey(id))
        {
            // Shown newest first, the top of the page is the end of the playlist: its kept copy shows at once.
            let prepared = await Task.detached(priority: .userInitiated) {
                (
                    PlaylistDetail(snapshot: cached.detail),
                    PlaylistEntryCollection(
                        entries: cached.detail.entries.map { PlaylistDetail.Entry(snapshot: $0) },
                        dateAddedByEntryID: cached.dates
                    )
                )
            }.value
            guard generation == request, !Task.isCancelled else { return }
            detail = prepared.0
            entries = prepared.1
            nextStartIndex = cached.nextStartIndex
            total = cached.total
            updatedDate = cached.updatedDate
            await prepareRows(request: request, pageID: pageRequest, updateHeader: true)
        }
        guard generation == request, !Task.isCancelled else { return }
        // Offline nothing is asked. A playlist that was downloaded whole shows every song it was
        // downloaded with; the copy kept from its page holds only the first of them.
        if OfflinePages.isOffline(accountID: accountID) {
            library = nil
            hasLoaded = false
            if let whole = OnPhoneLibrary.shared.playlist(id: id, summary: detail?.summary, accountID: accountID),
                whole.entries.count > entries.entries.count
            {
                detail = whole
                entries = PlaylistEntryCollection(entries: whole.entries, dateAddedByEntryID: [:])
                nextStartIndex = whole.entries.count
                total = whole.entries.count
                await prepareRows(request: request, pageID: pageRequest, updateHeader: true)
                guard generation == request, !Task.isCancelled else { return }
            } else if detail != nil {
                // Only what was kept can show: the rest of a longer playlist isn't here to load.
                total = min(total, entries.entries.count)
                nextStartIndex = total
            }
            hasError = detail == nil
            return
        }
        guard let library else {
            hasError = detail == nil
            return
        }
        do {
            let targetCount = sort.isDefault && !genres.isOn ? max(200, entries.entries.count) : Int.max
            let first = try await library.playlistPresentation(id: id)
            try Task.checkCancellation()
            guard generation == request else { return }
            let loadKey = LoadKey(id: id, source: LibrarySourceID(accountID: accountID, musicConnection: connection))
            // A long playlist that hasn't changed isn't fetched to its end again, and its rows aren't replaced.
            if reloadsInPlace, isShown(first) {
                hasLoaded = true
                reloads.markLoaded(loadKey, startedAt: started)
                return
            }
            var refreshed = await Task.detached(priority: .userInitiated) {
                PlaylistEntryCollection(entries: first.page.entries, dateAddedByEntryID: first.page.dateAddedByEntryID)
            }.value
            guard generation == request, !Task.isCancelled else { return }
            var offset = first.page.nextStartIndex
            var count = first.page.total
            // The first page gives the total, so the rest load a few at a time instead of one by one.
            let (pagesFrom, pagesTotal) = (offset, count)
            async let remaining = library.playlistEntryPages(
                id: id, from: pagesFrom, through: targetCount, total: pagesTotal)
            // Newest first, the songs at the top are the playlist's last: that page is asked for beside the rest
            // and shown as soon as it comes, rather than after the whole playlist.
            if sort.showsEndFirst, !reloadsInPlace, count > offset {
                let endStart = max(offset, count - 200)
                let end = try await library.playlistEntryPage(id: id, startIndex: endStart, limit: 200)
                try Task.checkCancellation()
                guard generation == request else { return }
                entries = PlaylistEntryCollection(entries: end.entries, dateAddedByEntryID: end.dateAddedByEntryID)
                var shown = first.detail
                shown.entries = entries.entries
                detail = shown
                updatedDate = first.updatedDate
                total = count
                hasLoaded = false
                await prepareRows(request: request, pageID: pageRequest, updateHeader: true)
                guard generation == request, !Task.isCancelled else { return }
            }
            let pages = try await remaining
            try Task.checkCancellation()
            guard generation == request else { return }
            if !pages.isEmpty {
                let previous = refreshed
                refreshed = await Task.detached(priority: .utility) {
                    var merged = previous
                    for page in pages {
                        merged.append(contentsOf: page.entries, dateAddedByEntryID: page.dateAddedByEntryID)
                    }
                    return merged
                }.value
            }
            offset = pages.last?.nextStartIndex ?? offset
            count = pages.last?.total ?? count
            guard generation == request, !Task.isCancelled else { return }
            entries = refreshed
            var loaded = first.detail
            loaded.entries = refreshed.entries
            detail = loaded
            updatedDate = first.updatedDate
            nextStartIndex = offset
            total = count
            hasLoaded = true
            await prepareRows(request: request, pageID: pageRequest, updateHeader: true)
            guard generation == request, !Task.isCancelled else { return }
            reloads.markLoaded(loadKey, startedAt: started)
            await saveFirstPage()
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            // What is on screen stays when asking again fails; the page asks once more when it is next shown.
            if !reloadsInPlace { hasError = true }
        }
    }

    /// Whether the playlist's first page came back as the one on screen: the same name and totals, the same date,
    /// and the same songs in the same places.
    private func isShown(_ first: PlaylistPresentation) -> Bool {
        guard let detail, first.detail.summary == detail.summary, first.detail.canEdit == detail.canEdit,
            first.detail.canDelete == detail.canDelete,
            first.updatedDate == updatedDate, first.page.total == total,
            first.page.entries.count <= entries.entries.count
        else { return false }
        return first.page.entries.elementsEqual(entries.entries.prefix(first.page.entries.count))
    }

    func loadMore(near index: Int) {
        guard index >= rows.count - 30, !hasError else { return }
        loadNextPage()
    }

    func loadNextPage() {
        guard !isLoading, !isSaving, !isPreparingSort, sort.isDefault,
            pageTask == nil, genreTask == nil, nextStartIndex < total
        else { return }
        hasError = false
        let request = generation
        let pageID = UUID()
        pageRequest = pageID
        pageTask = Task { [weak self] in
            guard let self else { return }
            defer { if pageRequest == pageID { pageTask = nil } }
            do { try await fetchPage(request: request, pageID: pageID, publish: true) } catch {
                if generation == request, pageRequest == pageID, !Task.isCancelled { hasError = true }
            }
        }
    }

    /// Shows only the songs of this genre and of the others chosen, or leaves it out again.
    func toggleGenre(_ id: SongGenre.ID) {
        guard !isSaving, !isPreparingSort else { return }
        genres.toggle(id)
        showChosenGenres()
        loadRestForGenres()
    }

    private func showAllGenres() {
        genres.showAll()
        showChosenGenres()
    }

    private func showChosenGenres() {
        guard genres.isOn else {
            chosen = nil
            return
        }
        let left = rows.filter { genres.shows($0.entry.song) }.enumerated().map { $0.element.moved(to: $0.offset) }
        chosen = (left, left.map(\.entry.song.track))
    }

    /// A long playlist loads as it is scrolled, but a genre's songs are wanted from all of it.
    private func loadRestForGenres() {
        guard genres.isOn, !hasAllSongs, !isLoading, genreTask == nil else { return }
        // From the playlist's end there is no going on; only loading the page again gets the songs before it.
        guard nextStartIndex < total else {
            if !Task.isCancelled { giveUpOnGenres() }
            return
        }
        cancelPaging()
        hasError = false
        let request = generation
        let pageID = pageRequest
        genreTask = Task { [weak self] in
            guard let self else { return }
            defer { if generation == request, pageRequest == pageID { genreTask = nil } }
            do {
                try await fetchRemainingPages(request: request, pageID: pageID)
                try Task.checkCancellation()
                await prepareRows(request: request, pageID: pageID)
            } catch {
                guard generation == request, pageRequest == pageID, !Task.isCancelled else { return }
                if genres.isOn { giveUpOnGenres() } else { hasError = true }
            }
        }
    }

    /// Some of a genre's songs are never shown as if they were all of them.
    private func giveUpOnGenres() {
        showAllGenres()
        showsGenreFailure = true
    }

    func changeSort(_ preference: PlaylistSortPreference) {
        guard sort != preference, !isSaving, !isLoadingChosenGenres, !isLoading || isReloadingInPlace else { return }
        if isLoading {
            // A reload behind the rows gives way to the order just chosen; the page asks again when next shown.
            generation = UUID()
            isLoading = false
            isReloadingInPlace = false
        }
        cancelPaging()
        sort = preference
        isPreparingSort = true
        hasError = false
        savePreference(preference)
        let request = generation
        let pageID = pageRequest
        sortTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == request, pageRequest == pageID {
                    isPreparingSort = false
                    sortTask = nil
                }
            }
            do {
                if !preference.isDefault, nextStartIndex < total {
                    try await fetchRemainingPages(request: request, pageID: pageID)
                }
                try Task.checkCancellation()
                await prepareRows(request: request, pageID: pageID)
            } catch {
                guard generation == request, pageRequest == pageID, !Task.isCancelled else { return }
                // An incomplete order is never shown as the one chosen: the songs on screen stay, in the order they
                // were in.
                guard !rows.isEmpty else {
                    hasError = true
                    return
                }
                sort = rowSort
                savePreference(rowSort)
                await prepareRows(request: request, pageID: pageID)
                guard generation == request, pageRequest == pageID, !Task.isCancelled else { return }
                showsSortFailure = true
            }
        }
    }

    private func savePreference(_ preference: PlaylistSortPreference) {
        guard let accountID = cacheAccountID, let id = cacheItemID else { return }
        let previous = preferenceTask
        preferenceTask = Task { [weak self] in
            await previous?.value
            do { try await PlaylistSortStore.shared.save(preference, accountID: accountID, playlistID: id) } catch {
                if self?.cacheAccountID == accountID, self?.cacheItemID == id { self?.showsSortError = true }
            }
        }
    }

    func prepareForEditing() async -> Bool {
        // Songs are moved among all of them, and rows that come meanwhile would move them too.
        showAllGenres()
        if genreTask != nil { cancelPaging() }
        changeSort(PlaylistSortPreference())
        await sortTask?.value
        return sort.isDefault && !isPreparingSort && !isLoading && !isSaving && detail?.canEdit == true
    }

    private func fetchPage(request: UUID, pageID: UUID, publish: Bool) async throws {
        guard let library, let id = cacheItemID else { throw URLError(.notConnectedToInternet) }
        let page = try await library.playlistEntryPage(id: id, startIndex: nextStartIndex, limit: 200)
        try Task.checkCancellation()
        guard generation == request, pageRequest == pageID else { throw CancellationError() }
        let previous = entries
        let start = rows.count
        let result = await Task.detached(priority: .utility) {
            var merged = previous
            merged.append(contentsOf: page.entries, dateAddedByEntryID: page.dateAddedByEntryID)
            let rows =
                publish
                ? merged.entries.dropFirst(previous.entries.count).enumerated().map {
                    PlaylistDisplayRow(entry: $0.element, index: start + $0.offset)
                } : []
            return (merged, rows, rows.map(\.entry.song.track), publish ? GenreCounts(merged.entries.map(\.song)) : nil)
        }.value
        try Task.checkCancellation()
        guard generation == request, pageRequest == pageID else { throw CancellationError() }
        entries = result.0
        detail?.entries = result.0.entries
        nextStartIndex = page.nextStartIndex
        total = page.total
        if publish {
            rows.append(contentsOf: result.1)
            displayedTracks.append(contentsOf: result.2)
            // A row of chips that came or went above the songs would move them in the middle of a scroll.
            if let counts = result.3 { genres.take(counts, keepsRow: true) }
        }
    }

    /// Loads every page still missing, a few at a time, for a display order that needs all of them.
    private func fetchRemainingPages(request: UUID, pageID: UUID) async throws {
        guard let library, let id = cacheItemID else { throw URLError(.notConnectedToInternet) }
        let pages = try await library.playlistEntryPages(id: id, from: nextStartIndex, through: .max, total: total)
        try Task.checkCancellation()
        guard generation == request, pageRequest == pageID else { throw CancellationError() }
        let previous = entries
        let merged = await Task.detached(priority: .utility) {
            var merged = previous
            for page in pages { merged.append(contentsOf: page.entries, dateAddedByEntryID: page.dateAddedByEntryID) }
            return merged
        }.value
        try Task.checkCancellation()
        guard generation == request, pageRequest == pageID else { throw CancellationError() }
        entries = merged
        detail?.entries = merged.entries
        if let last = pages.last {
            nextStartIndex = last.nextStartIndex
            total = last.total
        }
    }

    private func prepareRows(request: UUID, pageID: UUID, updateHeader: Bool = false) async {
        guard let detail else { return }
        let entries = self.entries
        let preference = sort
        let date = updatedDate
        // A saved page can hold only the end of a long playlist, which is read from there backwards.
        let isWhole = entries.entries.count >= total
        #if DEBUG
        let padTo = Self.debugRowCount
        #endif
        let prepared = await Task.detached(priority: .userInitiated) {
            let sorted = preference.orderedEntries(entries.entries, dateAddedByEntryID: entries.dateAddedByEntryID)
            #if DEBUG
            let ordered = Self.repeated(sorted, upTo: padTo)
            #else
            let ordered = sorted
            #endif
            let rows = ordered.enumerated().map { PlaylistDisplayRow(entry: $0.element, index: $0.offset) }
            var summary = detail.summary
            // allstarr's length leaves out the songs it streams, and Jellyfin's still counts songs that are gone: an
            // empty playlist lasted three minutes. With all of them here, they are added up instead.
            if isWhole {
                let lengths = entries.entries.map(\.song.track.duration)
                let sum = lengths.reduce(0) { $0 + ($1 ?? 0) }
                summary.duration = lengths.contains(nil) ? max(summary.duration, sum) : sum
            }
            let metadata = PlaylistFormatting.metadata(summary)
            let subtitle =
                date.map { date in
                    let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
                    let isThisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
                    return String(
                        localized: "\(metadata) · Updated \(date.formatted(isThisYear ? day : day.year()))")
                } ?? metadata
            var covers: [URL] = []
            var seen: Set<URL> = []
            if let url = detail.summary.artworkURL {
                covers = [url]
            } else {
                for entry in entries.entries {
                    if let url = entry.song.track.artworkURL, seen.insert(url).inserted { covers.append(url) }
                    if covers.count == 4 { break }
                }
            }
            return (
                rows, subtitle, covers, rows.map(\.entry.song.track), GenreCounts(entries.entries.map(\.song))
            )
        }.value
        guard generation == request, pageRequest == pageID, !Task.isCancelled else { return }
        rows = prepared.0
        rowSort = preference
        displayedTracks = prepared.3
        genres.take(prepared.4)
        showChosenGenres()
        if updateHeader {
            headerSubtitle = prepared.1
            coverURLs = prepared.2
        }
    }

    private func cancelPaging() {
        pageTask?.cancel()
        pageTask = nil
        sortTask?.cancel()
        sortTask = nil
        genreTask?.cancel()
        genreTask = nil
        pageRequest = UUID()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard sort.isDefault, !genres.isOn, !isPreparingSort, !isLoading, !isSaving,
            let previous = detail, previous.canEdit, let library,
            !source.isEmpty, source.allSatisfy({ previous.entries.indices.contains($0) }),
            let plan = PlaylistReorderPlan(
                entryIDs: previous.entries.map(\.id), fromOffsets: source, toOffset: destination),
            !plan.moves.isEmpty
        else { return }
        cancelPaging()
        var next = previous
        next.entries.move(fromOffsets: source, toOffset: destination)
        detail = next
        rows.move(fromOffsets: source, toOffset: destination)
        isSaving = true
        let request = generation
        Task {
            defer { if generation == request { isSaving = false } }
            do {
                for move in plan.moves {
                    guard generation == request else { return }
                    try await library.move(
                        entryId: move.entryID, inPlaylist: previous.summary.id, to: move.destinationIndex)
                }
                DownloadManager.shared.playlistChanged(previous.summary.id)
                guard generation == request else { return }
                await rebuildEntries(request: request)
                await saveFirstPage()
            } catch {
                guard generation == request else { return }
                // A drag can partially succeed; refresh server order before allowing another edit.
                do {
                    let current = try await library.playlistPresentation(
                        id: previous.summary.id, limit: max(200, previous.entries.count))
                    guard generation == request else { return }
                    detail = current.detail
                    nextStartIndex = current.page.nextStartIndex
                    total = current.page.total
                    await rebuildEntries(request: request)
                } catch {
                    guard generation == request else { return }
                    // The server can't say what it kept: the songs stay, in the order it last gave.
                    detail = previous
                    await rebuildEntries(request: request)
                }
                showsEditError = true
            }
        }
    }

    /// Renames the playlist on the server. False when it couldn't be saved, which the page reports.
    func rename(to name: String) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isSaving, !isPreparingSort, let current = detail, current.canEdit, let library else {
            return false
        }
        guard name != current.summary.name else { return true }
        let request = generation
        isSaving = true
        defer { if generation == request { isSaving = false } }
        do {
            try await library.renamePlaylist(id: current.summary.id, name: name)
            guard generation == request else { return false }
            // Only the name changes in place: pages that loaded during the request stay in the detail.
            detail?.summary.name = name
            PlaylistChanges.record(current.summary.id)
            PlaylistListChanges.shared.changed()
            DownloadManager.shared.playlistChanged(current.summary.id)
            await saveFirstPage()
            return true
        } catch {
            guard generation == request else { return false }
            showsEditError = true
            return false
        }
    }

    /// Deletes the playlist on the server. False when it couldn't be deleted, which the page reports.
    func deletePlaylist() async -> Bool {
        guard !isSaving, let current = detail, current.canDelete, let library else { return false }
        let request = generation
        isSaving = true
        defer { if generation == request { isSaving = false } }
        do {
            try await library.deletePlaylist(id: current.summary.id)
            guard generation == request else { return false }
            PlaylistChanges.record(current.summary.id)
            PlaylistListChanges.shared.deleted(current.summary.id)
            return true
        } catch {
            guard generation == request else { return false }
            showsDeleteError = true
            return false
        }
    }

    func delete(_ offsets: IndexSet) {
        guard sort.isDefault, !genres.isOn, !isPreparingSort, !isLoading, !isSaving,
            let previous = detail, previous.canEdit, let library,
            !offsets.isEmpty, offsets.allSatisfy({ previous.entries.indices.contains($0) })
        else { return }
        let ids = offsets.map { previous.entries[$0].id }
        cancelPaging()
        var next = previous
        next.entries.remove(atOffsets: offsets)
        next.summary.songCount = max(0, previous.summary.songCount - offsets.count)
        next.summary.duration = max(
            0, previous.summary.duration - offsets.reduce(0) { $0 + (previous.entries[$1].song.track.duration ?? 0) })
        detail = next
        rows.remove(atOffsets: offsets)
        isSaving = true
        let request = generation
        Task {
            defer { if generation == request { isSaving = false } }
            do {
                try await library.remove(entryIds: ids, fromPlaylist: previous.summary.id)
                DownloadManager.shared.playlistChanged(previous.summary.id)
                // The lists of playlists say how many songs each one has.
                PlaylistListChanges.shared.changed()
                guard generation == request else { return }
                nextStartIndex -= ids.count
                total = max(0, total - ids.count)
                await rebuildEntries(request: request)
                await saveFirstPage()
            } catch {
                guard generation == request else { return }
                detail = previous
                await rebuildEntries(request: request)
                showsEditError = true
            }
        }
    }

    private func rebuildEntries(request: UUID) async {
        guard let detail else { return }
        let dates = entries.dateAddedByEntryID
        let rebuilt = await Task.detached(priority: .userInitiated) {
            PlaylistEntryCollection(entries: detail.entries, dateAddedByEntryID: dates)
        }.value
        guard generation == request else { return }
        entries = rebuilt
        await prepareRows(request: request, pageID: pageRequest, updateHeader: true)
    }

    private func saveFirstPage() async {
        guard let detail, let accountID = cacheAccountID else { return }
        let request = generation
        let dates = entries.dateAddedByEntryID
        let date = updatedDate
        let total = self.total
        let cursor = min(nextStartIndex, 200)
        let snapshot = await Task.detached(priority: .utility) {
            var first = detail
            first.entries = Array(first.entries.prefix(200))
            let ids = Set(first.entries.map(\.id))
            return PlaylistScreenSnapshot(
                detail: first.snapshot, dates: dates.filter { ids.contains($0.key) }, updatedDate: date,
                nextStartIndex: cursor, total: total
            )
        }.value
        guard generation == request, cacheAccountID == accountID, cacheItemID == detail.summary.id else { return }
        try? await ResponseCache.shared.save(
            snapshot, accountID: accountID, key: "playlist-screen:\(detail.summary.id)")
        guard total > 200, nextStartIndex >= total else { return }
        let end = await Task.detached(priority: .utility) {
            var last = detail
            last.entries = Array(last.entries.suffix(200))
            let ids = Set(last.entries.map(\.id))
            return PlaylistScreenSnapshot(
                detail: last.snapshot, dates: dates.filter { ids.contains($0.key) }, updatedDate: date,
                nextStartIndex: total, total: total
            )
        }.value
        guard generation == request, cacheAccountID == accountID, cacheItemID == detail.summary.id else { return }
        try? await ResponseCache.shared.save(end, accountID: accountID, key: Self.endCacheKey(detail.summary.id))
    }

    private static func endCacheKey(_ id: String) -> String { "playlist-screen-end:\(id)" }
}

extension PlaylistSortPreference {
    /// The playlist's own order, backwards: the page starts with its last songs.
    fileprivate var showsEndFirst: Bool { option == .playlistOrder && isReversed }
}
