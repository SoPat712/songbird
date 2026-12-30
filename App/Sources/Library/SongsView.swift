import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The song library, paged in the listener's chosen order.
struct SongsView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(LibraryPlaybackCoordinator.self) private var playbackCoordinator
    @AppStorage("library.songs.sort") private var sortValue = SongSort.title.rawValue
    @State private var model = SongsModel()
    @State private var selection = SongSelection()
    @State private var downloads = DownloadManager.shared
    @State private var playbackTask: Task<Void, Never>?
    @State private var playbackRequest = UUID()
    @State private var isPreparingPlayback = false
    @State private var showsPlaybackError = false

    private var sort: Binding<SongSort> {
        Binding(get: { SongSort(rawValue: sortValue) ?? .title }, set: { sortValue = $0.rawValue })
    }

    var body: some View {
        let connection = accounts.currentMusicConnection
        let request = SongsRequest(source: currentSource, sort: sort.wrappedValue)
        let isCurrent =
            model.request?.source.library == request.source.library && model.request?.sort == request.sort
        // Offline mode, or a server that doesn't answer: the list is what it last saved, and a song that isn't on
        // the phone keeps its row, dimmed, with its cover greyed.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        let onPhone = isOffline ? OnPhoneLibrary.shared.index(accountID: request.source.accountID) : nil

        SongsContent(
            songs: isCurrent ? model.rows.listed : [],
            sections: isCurrent ? model.rows.sections : [],
            total: isCurrent ? model.rows.total : nil,
            isLoading: !isCurrent || (model.isLoading && !model.isRefreshing),
            hasError: isCurrent && model.hasError,
            hasNothingSaved: isCurrent && isOffline && model.hasNothingSaved,
            sort: sort,
            refresh: {
                // Offline, a pull looks for the server again; the list loads by itself once it answers.
                if isOffline {
                    await OfflinePages.lookForServer(accounts: accounts, downloads: downloads)
                } else {
                    await model.load(connection: connection, request: request, isOffline: false)
                }
            },
            retry: { await model.retry(connection: connection, request: request) },
            loadMore: { await model.loadMore(near: $0) },
            fetchEarlier: { await model.fetchEarlier() },
            addEarlier: { model.addEarlier() },
            hasEarlier: isCurrent && model.rows.hasEarlier,
            jump: { await model.loadThrough(letter: $0, backwards: $1) },
            // Reads the account and sort when tapped, so rows can keep this across redraws.
            play: { song in startPlayback(song: song, shuffle: false) },
            canShuffle: onPhone.map { !$0.isEmpty }
                ?? !(connection == nil || isPreparingPlayback || (isCurrent && model.rows.total == 0)),
            shuffle: { startPlayback(song: nil, shuffle: true) }
        )
        .environment(\.onPhoneIndex, onPhone)
        .songSelectionHost(selection, songs: isCurrent ? model.rows.listed : [])
        .task(id: SongsLoad(request: request, isOffline: isOffline)) {
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            await model.show(connection: connection, request: request, isOffline: isOffline)
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("songs") }
            #endif
        }
        .onChange(of: currentSource.library) {
            playbackTask?.cancel()
            playbackRequest = UUID()
            isPreparingPlayback = false
            showsPlaybackError = false
        }
        .onDisappear {
            playbackTask?.cancel()
            playbackRequest = UUID()
            isPreparingPlayback = false
        }
        .alert("Couldn't load all songs", isPresented: $showsPlaybackError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again. Songs already loaded can keep playing.")
        }
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    /// Offline, only what is on the phone plays: the tapped song and the songs on the phone listed after it, or
    /// for Shuffle every song on the phone, whether or not the saved list reaches it. Nothing more is loaded.
    private func playOnPhone(song: LibraryTrack?) {
        playbackTask?.cancel()
        playbackRequest = UUID()
        isPreparingPlayback = false
        let accountID = accounts.currentAccountId
        let context = QueueContext(kind: .songs, title: String(localized: "Songs"))
        guard let song else {
            let tracks = OnPhoneLibrary.shared.listedTracks(accountID: accountID)
            if !tracks.isEmpty { player.play(tracks, context: context, shuffle: true) }
            return
        }
        let request = SongsRequest(source: currentSource, sort: sort.wrappedValue)
        let loaded = model.request == request ? model.rows.listed : []
        guard let index = loaded.firstIndex(where: { $0.id == song.id }) else { return }
        let onPhone = OnPhoneLibrary.shared.index(accountID: accountID)
        let later = onPhone.playable(loaded[(index + 1)...].map(\.track))
        player.play([song.track] + later, context: context)
    }

    private func startPlayback(song: LibraryTrack?, shuffle: Bool) {
        if OfflinePages.isOffline(accounts: accounts, downloads: downloads) {
            playOnPhone(song: song)
            return
        }
        let connection = accounts.currentMusicConnection
        let request = SongsRequest(source: currentSource, sort: sort.wrappedValue)
        guard let connection else { return }
        let loaded = model.request == request ? model.rows.listed : []
        if let song, !loaded.contains(where: { $0.id == song.id }) { return }
        playbackTask?.cancel()
        let operation = UUID()
        playbackRequest = operation
        let requestToken = player.beginPlaybackRequest()
        isPreparingPlayback = true
        let context = QueueContext(kind: .songs, id: operation.uuidString, title: String(localized: "Songs"))
        let loadedOffset = model.rows.end
        let loadedTotal = model.rows.total
        let loadedLast = model.rows.waiting.map(\.track)
        let missingOpening = model.rows.missingOpening
        playbackTask = Task {
            defer { if playbackRequest == operation { isPreparingPlayback = false } }
            do {
                try Task.checkCancellation()
                guard request.source.library == currentSource.library, playbackRequest == operation,
                    player.playbackRequestToken == requestToken
                else { return }
                let library = connection.musicLibrary
                let offset: Int
                let total: Int
                let seen: Set<String>
                var last: [PlayableTrack] = []
                var opening: SongRows.Opening?
                if let song, let index = loaded.firstIndex(where: { $0.id == song.id }) {
                    player.play([song.track], context: context, requestToken: requestToken)
                    player.appendToContext(loaded.dropFirst(index + 1).map(\.track))
                    offset = loadedOffset
                    total = loadedTotal ?? offset
                    seen = Set(loaded.map(\.id))
                    last = loadedLast
                    opening = missingOpening
                } else {
                    let first = try await library.shuffleStart(sort: request.sort)
                    try Task.checkCancellation()
                    guard request.source.library == currentSource.library, playbackRequest == operation,
                        player.playbackRequestToken == requestToken
                    else { return }
                    guard !first.songs.isEmpty else { return }
                    let tracks = first.songs.map(\.track)
                    player.play(tracks, context: context, shuffle: shuffle, requestToken: requestToken)
                    offset = first.nextStartIndex
                    total = first.total
                    seen = Set(tracks.map(\.id))
                }
                isPreparingPlayback = false
                playbackCoordinator.continueLoading(
                    library: library, sort: request.sort, offset: offset, total: total, last: last,
                    opening: opening, seen: seen, context: context, accounts: accounts, player: player,
                    requestToken: requestToken
                ) {
                    guard request.source.library == currentSource.library, playbackRequest == operation,
                        player.playbackRequestToken == requestToken
                    else { return }
                    showsPlaybackError = true
                }
            } catch {
                guard !Task.isCancelled, request.source.library == currentSource.library, playbackRequest == operation,
                    player.playbackRequestToken == requestToken
                else { return }
                showsPlaybackError = true
            }
        }
    }
}

struct SongsContent: View {
    let songs: [LibraryTrack]
    let sections: [SongLetterSection]
    let total: Int?
    let isLoading: Bool
    let hasError: Bool
    /// Offline with no list ever saved: the rows keep their shape, drawn empty and still.
    var hasNothingSaved = false
    @Binding var sort: SongSort
    let refresh: @MainActor @Sendable () async -> Void
    /// Tries again what failed: the list, or its next page.
    let retry: @MainActor @Sendable () async -> Void
    let loadMore: @MainActor @Sendable (String) async -> Void
    /// Fetches the songs before the first loaded one; true once they can be added.
    let fetchEarlier: @MainActor @Sendable () async -> Bool
    /// False when the list has been loaded anew in the meantime.
    let addEarlier: @MainActor () -> Bool
    /// The list begins at a letter, with songs before it that aren't loaded.
    var hasEarlier = false
    let jump: @MainActor @Sendable (String, Bool) async -> LetterIndexNavigation.Target?
    let play: @MainActor (LibraryTrack) -> Void
    var canShuffle = false
    /// Shuffle all songs, beside the sort menu in the top bar's pill; nil leaves the pill with sort alone.
    var shuffle: (@MainActor () -> Void)?
    var showsSongContextMenus = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.titleStandsInBar) private var titleStandsInBar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The letter a jump is going to.
    @State private var indexedLetter = "A"
    @State private var indexMark = LetterIndexMark()
    @State private var indexInset = LetterIndexInset()
    @State private var indexTask: Task<Void, Never>?
    /// The letter the finger reached while a jump was still loading; that jump continues to it when it lands.
    @State private var pendingIndexJump: (letter: String, backwards: Bool)?
    @State private var isScrollingByHand = false
    @State private var isAtRest = true
    @State private var coasting = CoastingList()
    /// The newest jump's scroll while it is on its way.
    @State private var glide: UUID?
    @State private var topRow = SongsTopRow()
    @State private var earlierTask: Task<Void, Never>?

    var body: some View {
        let header = LibraryPageHeader(
            title: String(localized: "Songs"), count: total, spokenCount: total.map { HomeFormatting.songCount($0) },
            isBesideLetters: sort == .title)
        let headerHeight = LibraryPageHeader.height(titleStandsInBar: titleStandsInBar)
        GeometryReader { page in
            // SwiftUI measures on the main thread; the proxy only isn't marked for it.
            nonisolated(unsafe) let geometry = page
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        header.standsIn(coasting).onGeometryChange(for: CGFloat.self) { header in
                            max(headerHeight, header.frame(in: .global).maxY - geometry.frame(in: .global).minY)
                        } action: {
                            indexInset.top = $0
                        }
                        PlaceholderReveal(isPlaceholder: songs.isEmpty && isLoading, spacing: 8) {
                            if songs.isEmpty {
                                emptyState
                                    .fillsLibraryPage(height: geometry.size.height, alignment: .top)
                                    .revealSlot(0)
                            } else {
                                let slots = revealSlots
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    if sort == .title {
                                        ForEach(Array(sections.enumerated()), id: \.element.id) { offset, section in
                                            Text(section.id)
                                                .font(.footnote.bold())
                                                .foregroundStyle(.secondary)
                                                .padding(.top, offset == 0 ? 2 : 6)
                                                .padding(.bottom, 2)
                                                .tellsTopRow(hasEarlier ? topRow : nil, id: section.id) {
                                                    geometry.frame(in: .global)
                                                }
                                                .tellsLetterIndex(
                                                    indexMark, letter: section.id,
                                                    top: { geometry.frame(in: .global).minY },
                                                    order: { sections.map(\.id) }
                                                )
                                                .id(section.id)
                                                .accessibilityAddTraits(.isHeader)
                                                .revealSlot(slots[Self.headingSlotID(section.id)])
                                            ForEach(section.songs) { song in
                                                row(song)
                                                    .tellsTopRow(hasEarlier ? topRow : nil, id: song.id) {
                                                        geometry.frame(in: .global)
                                                    }
                                                    .revealSlot(slots[song.id])
                                            }
                                        }
                                    } else {
                                        ForEach(songs) { song in
                                            row(song).revealSlot(slots[song.id])
                                        }
                                    }
                                }
                                .padding(.leading, pageMargin)
                                // The letters at the edge need 32 points.
                                .padding(
                                    .trailing,
                                    sort == .title && !dynamicTypeSize.isAccessibilitySize
                                        ? max(32, pageMargin) : pageMargin
                                )
                                .environment(
                                    \.songRowsAreBesideLetters,
                                    sort == .title && !dynamicTypeSize.isAccessibilitySize)
                                if isLoading {
                                    MoreRowsLoading(spokenLabel: String(localized: "Loading more songs"))
                                } else if hasError {
                                    pageError
                                        .transition(.opacity)
                                }
                            }
                        } placeholder: {
                            VStack(alignment: .leading, spacing: 0) {
                                if sort == .title {
                                    // Room for the first letter's heading, so the rows land where the songs will.
                                    Text(verbatim: "A")
                                        .font(.footnote.bold())
                                        .padding(.vertical, 2)
                                        .hidden()
                                }
                                ShimmerSkeleton(
                                    showsTitle: false, firstSlot: sort == .title ? 1 : 0, wideCount: 16)
                            }
                            .padding(.horizontal, pageMargin)
                            .accessibilityLabel("Loading songs")
                        }
                    }
                    .padding(.bottom, 20)
                    .phoneLandscapeReadingWidth()
                    .frame(maxWidth: .infinity)
                }
                .libraryTitleInBar(header)
                .refreshesItself(automatically: songs.count <= QuietRefreshRule.longestListReloaded) { await refresh() }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        sortMenu(proxy: proxy)
                        if let shuffle {
                            Button(action: shuffle) {
                                Image(systemName: "shuffle")
                                    .accessibilityHidden(true)
                            }
                            .disabled(!canShuffle)
                            .accessibilityLabel("Shuffle all songs")
                        }
                    }
                }
                .onScrollPhaseChange { _, phase in
                    isScrollingByHand = phase == .interacting || phase == .decelerating
                    isAtRest = phase == .idle
                    if phase == .interacting {
                        indexMark.scrolledByHand()
                        topRow.landing = nil
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { previous, current in
                    // A few screens before the first loaded song, so that a scroll up seldom meets the list's edge.
                    if isScrollingByHand, current < previous, current < 3_000 {
                        bringEarlier()
                    }
                }
                .onChange(of: songs.first?.id) { keepPlace(proxy: proxy) }
                .overlay(alignment: .topTrailing) {
                    if sort == .title, !songs.isEmpty, !dynamicTypeSize.isAccessibilitySize {
                        LetterIndexPlacement(inset: indexInset, availableHeight: geometry.size.height) { height in
                            index(proxy: proxy, height: height)
                        }
                        .phoneLandscapeReadingWidth(alignment: .trailing)
                        .frame(maxWidth: .infinity)
                    }
                }
                .onDisappear {
                    glide = nil
                    topRow.landing = nil
                    indexTask?.cancel()
                    indexTask = nil
                    giveUpEarlier()
                }
                .onChange(of: sort) {
                    indexTask?.cancel()
                    indexTask = nil
                    giveUpEarlier()
                    indexedLetter = "A"
                    indexMark.start(at: "A")
                }
                #if DEBUG
                .task(id: songs.isEmpty) {
                    // `-SongbirdDebugIndexScrub <letter>`: drags the letter index like a fast finger, down to "#" and
                    // back up to the letter, and stays there, saying on stderr what the list holds afterwards.
                    guard !songs.isEmpty, !DebugIndexScrub.hasRun,
                        let stop = UserDefaults.standard.string(forKey: "SongbirdDebugIndexScrub")
                    else { return }
                    DebugIndexScrub.hasRun = true
                    try? await Task.sleep(for: .seconds(2))
                    let letters = SongLetterSection.index
                    let back = letters.reversed().drop { $0 != "#" }.dropFirst().prefix { $0 != stop } + [stop]
                    for letter in letters + back {
                        jump(to: letter, proxy: proxy, animated: false)
                        try? await Task.sleep(
                            for: .milliseconds(
                                UserDefaults.standard.integer(forKey: "SongbirdDebugIndexScrubStep").nonZero ?? 25))
                    }
                }
                #endif
            }
        }
    }

    private func sortMenu(proxy: ScrollViewProxy) -> some View {
        LibrarySortMenu("Sort songs", currentChoice: sort.libraryTitle) {
            Picker("Sort songs", selection: $sort) {
                ForEach(SongSort.allCases, id: \.self) { option in
                    Text(option.libraryTitle).tag(option)
                }
            }
            if dynamicTypeSize.isAccessibilitySize, sort == .title, !songs.isEmpty {
                Menu("Jump to Letter") {
                    ForEach(SongLetterSection.index, id: \.self) { letter in
                        Button("Jump to \(letter)") { jump(to: letter, proxy: proxy) }
                    }
                }
                .accessibilityLabel("Jump to Letter")
            }
        }
    }

    private func row(_ song: LibraryTrack) -> some View {
        SongsRow(
            song: song,
            subtitle: [
                MediaTitleFormatting.artist(song.track.artist), MediaTitleFormatting.knownAlbum(song.track.album),
            ].compactMap { $0 }.joined(separator: " · "), showsContextMenu: showsSongContextMenus, play: { play(song) }
        )
        .equatable()
        .onAppear { Task { await loadMore(song.id) } }
    }

    private static func headingSlotID(_ letter: String) -> String { "heading:\(letter)" }

    /// Slots for the rows that can be on screen when the first songs arrive, headings included.
    private var revealSlots: PlaceholderRevealSlots<String> {
        let timing = PlaceholderRevealTiming.standard
        let visible = timing.lastStaggeredSlot + 1
        guard sort == .title else { return timing.slots(for: songs.prefix(visible).map(\.id)) }
        return timing.slots(
            for: sections.lazy.flatMap { section in
                [Self.headingSlotID(section.id)] + section.songs.prefix(visible).map(\.id)
            })
    }

    @ViewBuilder
    private var emptyState: some View {
        if isLoading {
            // The placeholder stands in while the first page loads.
        } else if hasNothingSaved {
            SavedPagePlaceholder()
                .padding(.horizontal, pageMargin)
        } else if hasError {
            PageLoadError(
                title: String(localized: "Couldn't load songs"),
                spokenRetryLabel: String(localized: "Try loading songs again"), retry: refresh
            )
        } else {
            ContentUnavailableView("No songs yet", systemImage: "music.note")
        }
    }

    /// The next page of the list didn't come.
    private var pageError: some View {
        InlineLoadError(
            message: String(localized: "Couldn't load songs"),
            spokenRetryLabel: String(localized: "Try loading songs again"),
            retry: {
                await retry()
                bringEarlier()
            }
        )
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func index(proxy: ScrollViewProxy, height: CGFloat) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            Menu {
                ForEach(SongLetterSection.index, id: \.self) { letter in
                    Button("Jump to \(letter)") { jump(to: letter, proxy: proxy) }
                }
            } label: {
                Text("A–Z")
                    .font(.footnote.bold())
                    .foregroundStyle(SongbirdColor.accent)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Jump to Letter")
        } else {
            // Songs load page by page, so the slider can't know which letters are empty; none are faded.
            LetterIndexBar(
                height: height, mark: indexMark, inset: indexInset,
                select: { letter, glides in jump(to: letter, proxy: proxy, animated: glides) },
                step: { offset in
                    let current = SongLetterSection.index.firstIndex(of: indexMark.letter) ?? 0
                    jump(
                        to: SongLetterSection.index[min(26, max(0, current + offset))], proxy: proxy,
                        backwards: offset < 0)
                }
            )
        }
    }

    private func jump(to letter: String, proxy: ScrollViewProxy, animated: Bool = true, backwards: Bool = false) {
        indexedLetter = letter
        indexMark.jump(to: letter)
        giveUpEarlier()
        topRow.isKept = false
        if coasting.stop() { isAtRest = true }
        // A scrub passes many letters while a page loads; cancelling each one meant nothing landed until the
        // finger stopped. The running jump finishes, scrolls, then continues to wherever the finger is now.
        if indexTask != nil {
            pendingIndexJump = (letter, backwards)
            return
        }
        indexTask = Task {
            var wanted: (letter: String, backwards: Bool)? = (letter, backwards)
            var retries = 0
            while let next = wanted, !Task.isCancelled {
                pendingIndexJump = nil
                topRow.landing = LetterIndexNavigation.Target(letter: next.letter, usesHeaderAnchor: false)
                let landed = await jump(next.letter, next.backwards)
                #if DEBUG
                DebugIndexScrub.trace(
                    "view asked \(next.letter) got \(landed?.letter ?? "nil") finger=\(indexedLetter) pending=\(pendingIndexJump?.letter ?? "-")"
                )
                #endif
                guard let target = landed, !Task.isCancelled else {
                    // A letter that didn't land (a newer load replaced it) must not end the scrub: stopping here left
                    // a part-loaded page and a spinner while the finger was on another letter.
                    // Finish on the finger's letter instead.
                    guard !Task.isCancelled else { break }
                    if let pending = pendingIndexJump {
                        wanted = pending
                        retries = 0
                    } else if next.letter != indexedLetter {
                        wanted = (indexedLetter, next.backwards)
                        retries = 0
                    } else if retries < 2 {
                        // The finger's own letter was replaced by another load (a refresh of the page, say). Giving
                        // up here left the list on whatever page it had, with the index on a letter it didn't
                        // show; once the other load has had a moment, the letter is asked for again.
                        retries += 1
                        try? await Task.sleep(for: .milliseconds(200))
                        wanted = pendingIndexJump ?? next
                    } else {
                        wanted = nil
                    }
                    continue
                }
                retries = 0
                // A new page's sections may not be in the view tree yet, and a scroll to them does nothing then:
                // `keepPlace` lands there once they are. The scroll below is for a letter the list already held.
                topRow.landing = target
                await Task.yield()
                guard !Task.isCancelled else { break }
                if pendingIndexJump == nil {
                    indexedLetter = target.letter
                    indexMark.jump(to: target.letter)
                }
                let scroll = UUID()
                glide = scroll
                withAnimation(animated && !reduceMotion ? .smooth(duration: 0.25) : nil) {
                    self.scroll(to: target, proxy: proxy)
                } completion: {
                    if glide == scroll { glide = nil }
                }
                wanted = pendingIndexJump
            }
            indexTask = nil
            // The songs before the letter, so that they are in place when the list is pulled down.
            bringEarlier(after: .milliseconds(400))
        }
    }

    private func scroll(to target: LetterIndexNavigation.Target, proxy: ScrollViewProxy) {
        // The first letter is the top of the page, title and chips included.
        proxy.scrollTo(
            target.usesHeaderAnchor ? AnyHashable(LibraryPageHeader.topID) : AnyHashable(target.letter), anchor: .top)
    }

    /// Fetches the songs before the loaded ones and adds them once nothing moves the list: only then can it keep its
    /// place. After a jump it waits a moment first, for the letters a finger only passes.
    private func bringEarlier(after pause: Duration = .zero) {
        guard earlierTask == nil else { return }
        earlierTask = Task {
            try? await Task.sleep(for: pause)
            if !Task.isCancelled { topRow.landing = nil }
            if !Task.isCancelled, indexInset.heldTop == nil, await fetchEarlier() {
                while !Task.isCancelled, !isAtRest || glide != nil || indexTask != nil || indexInset.heldTop != nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if !Task.isCancelled { topRow.isKept = addEarlier() }
            }
            if !Task.isCancelled { earlierTask = nil }
        }
    }

    private func giveUpEarlier() {
        earlierTask?.cancel()
        earlierTask = nil
    }

    /// The list begins with another song, and its place among the new ones means nothing. With songs added above, the
    /// row that was near its top goes back to where it was: the list stood 200 songs earlier, and the letters between
    /// were skipped. With the songs of a letter jumped to, it goes to that letter.
    private func keepPlace(proxy: ScrollViewProxy) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        if topRow.isKept, let id = topRow.id {
            topRow.isKept = false
            withTransaction(transaction) { proxy.scrollTo(id, anchor: topRow.anchor) }
        } else if let landing = topRow.landing, sections.contains(where: { $0.id == landing.letter }) {
            withTransaction(transaction) { scroll(to: landing, proxy: proxy) }
        }
    }
}

/// The row that stands near the top of the list, and where. Not observed: it changes with every frame of a scroll, and
/// only `keepPlace` reads it.
@MainActor
private final class SongsTopRow {
    var id: String?
    /// The point that lies on the same place in the row and in the list, both ways: scrolled to it, the row stands
    /// where it stood.
    var anchor = UnitPoint.top
    /// Songs are about to be added above.
    var isKept = false
    /// Where a jump goes, until the list stands there.
    var landing: LetterIndexNavigation.Target?
}

extension View {
    /// Only the one row or heading under a line near the list's top has something to tell. `list` is the list's frame on
    /// the screen. Without a `topRow` no row reads its place, which each would do for every frame of a scroll.
    fileprivate func tellsTopRow(
        _ topRow: SongsTopRow?, id: String, list: @escaping @Sendable () -> CGRect
    ) -> some View {
        let isAsked = topRow != nil
        return onGeometryChange(for: UnitPoint?.self) { row in
            guard isAsked else { return nil }
            let row = row.frame(in: .global)
            let list = list()
            guard row.minY - list.minY <= 80, row.maxY - list.minY > 80 else { return nil }
            return UnitPoint(
                x: (row.minX - list.minX) / max(1, list.width - row.width),
                y: (row.minY - list.minY) / max(1, list.height - row.height))
        } action: { anchor in
            guard let anchor, let topRow else { return }
            topRow.id = id
            topRow.anchor = anchor
        }
    }
}

#if DEBUG
@MainActor
enum DebugIndexScrub {
    static var hasRun = false
    static let isOn = UserDefaults.standard.string(forKey: "SongbirdDebugIndexScrub") != nil
    /// `-SongbirdDebugIndexScrubEnd YES`: "#" loads the list's last page, as on a library whose songs all start
    /// with a letter, whatever this server's order is.
    static let endsAtLastPage = UserDefaults.standard.bool(forKey: "SongbirdDebugIndexScrubEnd")

    static func trace(_ message: @autoclosure () -> String) {
        guard isOn else { return }
        FileHandle.standardError.write(Data("INDEXSCRUB \(message())\n".utf8))
    }
}

extension Int {
    fileprivate var nonZero: Int? { self == 0 ? nil : self }
}
#endif

/// A Songs row that redraws only when what it shows changes. Its play action reads the page's
/// state when tapped, so keeping an earlier copy of it is safe.
private struct SongsRow: View, Equatable {
    let song: LibraryTrack
    let subtitle: String
    let showsContextMenu: Bool
    let play: @MainActor () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.song == rhs.song && lhs.subtitle == rhs.subtitle && lhs.showsContextMenu == rhs.showsContextMenu
    }

    var body: some View {
        LibrarySongRow(
            song: song, subtitle: subtitle, play: play, showsContextMenu: showsContextMenu, isLibraryList: true,
            marksOwnSongs: false
        )
    }
}

extension SongSort {
    fileprivate var libraryTitle: String {
        switch self {
        case .title: String(localized: "Title", comment: "Library sort order.")
        case .artist: String(localized: "Artist", comment: "Library sort order.")
        case .album: String(localized: "Album", comment: "Library sort order.")
        case .recentlyAdded: String(localized: "Recently added", comment: "Library sort order.")
        case .mostPlayed: String(localized: "Most played", comment: "Library sort order.")
        }
    }
}

private struct SongsRequest: Hashable {
    let source: LibrarySourceID
    let sort: SongSort
}

/// What the page loads for: the list asked for, and whether the server may be asked. A change of either loads again.
private struct SongsLoad: Hashable {
    let request: SongsRequest
    let isOffline: Bool
}

@MainActor
@Observable
private final class SongsModel {
    private(set) var request: SongsRequest?
    private(set) var rows = SongRows(isByTitle: true)
    private(set) var isLoading = true
    private(set) var hasError = false
    private(set) var isRefreshing = false
    /// Offline with no list ever saved for this order.
    private(set) var hasNothingSaved = false
    private var isOffline = false
    /// The rows came from the saved list. When the server is back only the first page is asked for again, not a
    /// request for every two hundred of the saved rows.
    private var showsSavedList = false
    /// The list was read from the server to its asked length, so showing the page again needs no other read: a page
    /// left for a minute reads itself again (`refreshesItself`).
    private var isLoaded = false
    /// The end of the list came on screen while it was being read again, when no further page could be asked for.
    private var wantsMore = false
    /// Which end of the list a page couldn't be read for; nil when it was the list itself.
    private var failedPage: Edge?
    private var library: (any MusicLibraryClient)?
    private var generation = UUID() {
        didSet { waitingPage = nil }
    }
    private var pageTask: Task<Void, Never>?
    private var supportsLetterOffset = true
    private var isJumping = false
    /// Songs before the loaded ones, fetched and not in the list yet.
    @ObservationIgnored private var waitingPage: (songs: [LibraryTrack], start: Int, total: Int)?
    /// Where each letter starts in the whole list, as the server last counted it.
    private var letterOffsets: [String: Int] = [:]

    private enum Edge { case start, end }

    /// The page is on screen: its list is loaded, unless it already is.
    func show(connection: MusicAccountConnection?, request: SongsRequest, isOffline: Bool) async {
        if isLoaded, self.request == request, !isOffline, !self.isOffline {
            library = connection.map { $0.musicLibrary }
            return
        }
        await load(connection: connection, request: request, isOffline: isOffline)
    }

    func load(connection: MusicAccountConnection?, request: SongsRequest, isOffline: Bool) async {
        wantsMore = false
        await read(connection: connection, request: request, isOffline: isOffline)
        // Without this the list looked as if it ended where the rows had been when the read began.
        if wantsMore, !hasError { await loadPage() }
    }

    func retry(connection: MusicAccountConnection?, request: SongsRequest) async {
        guard let failedPage, self.request == request, !isOffline else {
            return await load(connection: connection, request: request, isOffline: isOffline)
        }
        await loadPage(backwards: failedPage == .start)
    }

    private func read(connection: MusicAccountConnection?, request: SongsRequest, isOffline: Bool) async {
        isLoaded = false
        failedPage = nil
        pageTask?.cancel()
        pageTask = nil
        let requestID = UUID()
        generation = requestID
        // Other music libraries are another list: where this one was left says nothing about it.
        let sameRequest =
            self.request?.source.library == request.source.library && self.request?.sort == request.sort
        self.request = request
        self.isOffline = isOffline
        // Offline the model holds no way to the server, so nothing in it can ask.
        library = isOffline ? nil : connection.map { $0.musicLibrary }
        let isByTitle = request.sort == .title
        if !sameRequest { rows = SongRows(isByTitle: isByTitle) }
        hasError = false
        supportsLetterOffset = !isOffline
        isJumping = false
        letterOffsets = [:]
        if isOffline {
            await showSaved(requestID: requestID, request: request)
            return
        }
        hasNothingSaved = false
        isRefreshing = rows.total != nil
        isLoading = true
        defer { if generation == requestID { isLoading = false } }
        if rows.songs.isEmpty,
            let cached = await ScreenResponseCache.loadPage(
                LibraryTrack.self, accountID: request.source.accountID, key: "songs:\(request.sort.rawValue)"
            )
        {
            guard generation == requestID, !Task.isCancelled else { return }
            rows.append(cached.items, count: cached.nextStartIndex, total: cached.total)
            isRefreshing = true
        }
        guard generation == requestID, !Task.isCancelled else { return }
        guard let library else {
            hasError = rows.total == nil
            return
        }
        do {
            let old = rows
            let targetCount = showsSavedList ? 200 : max(200, old.end - old.start)
            showsSavedList = false
            var fresh = SongRows(
                isByTitle: isByTitle, start: sameRequest ? old.start : 0,
                openingCount: sameRequest ? old.openingCount : nil)
            var first = try await library.songs(sort: request.sort, startIndex: fresh.start, limit: 200)
            if first.songs.isEmpty, fresh.start > 0 {
                // The list has become shorter than the place it was left at.
                fresh = SongRows(isByTitle: isByTitle)
                first = try await library.songs(sort: request.sort, startIndex: 0, limit: 200)
            }
            try Task.checkCancellation()
            guard generation == requestID else { return }
            // A list that begins with more than a page of titles without a letter starts at its letters.
            if isByTitle, fresh.start == 0, !first.songs.isEmpty, first.songs.count < first.total,
                SongLetterSection.group(first.songs).map(\.id) == ["#"]
            {
                // Where that can't be asked, the page that is here is shown.
                let opening = (try? await Self.openingCount(library)) ?? 0
                if opening > 0, opening < first.total,
                    let letters = try? await library.songs(sort: .title, startIndex: opening, limit: 200)
                {
                    fresh = SongRows(isByTitle: true, start: opening, openingCount: opening)
                    first = letters
                }
                try Task.checkCancellation()
                guard generation == requestID else { return }
            }
            fresh.append(first.songs, total: first.total)
            let firstSongs = fresh.songs
            while fresh.end - fresh.start < targetCount, !fresh.reachesEnd {
                let page = try await library.songs(sort: request.sort, startIndex: fresh.end, limit: 200)
                try Task.checkCancellation()
                guard generation == requestID else { return }
                fresh.append(page.songs, total: page.total)
            }
            while fresh.reachesEnd, fresh.hasMore, fresh.openingLoaded < old.openingLoaded {
                try await Self.addOpening(to: &fresh, from: library)
                try Task.checkCancellation()
                guard generation == requestID else { return }
            }
            if rows != fresh { rows = fresh }
            isLoaded = true
            if fresh.start == 0 {
                await ScreenResponseCache.savePage(
                    firstSongs, total: first.total, nextStartIndex: first.songs.count,
                    accountID: request.source.accountID, key: "songs:\(request.sort.rawValue)")
            }
            if !fresh.hasEarlier {
                // Everything loaded, not the first page alone, is kept where iOS doesn't purge it, for offline.
                await SavedPages.saveList(
                    fresh.songs, total: fresh.total ?? first.total, accountID: request.source.accountID,
                    key: SavedPages.key("songs:\(request.sort.rawValue)", libraries: request.source.musicLibraryIDs)
                )
            }
        } catch {
            guard generation == requestID, !Task.isCancelled else { return }
            hasError = true
        }
    }

    /// The list as it was last saved, with the server asked nothing: how Songs is shown in Offline mode and while
    /// the server doesn't answer. What the page already holds stays as it is, and no further page is asked for.
    private func showSaved(requestID: UUID, request: SongsRequest) async {
        if rows.songs.isEmpty {
            isLoading = true
            let key = SavedPages.key("songs:\(request.sort.rawValue)", libraries: request.source.musicLibraryIDs)
            if case .saved(let saved) = await SavedPages.list(
                LibraryTrack.self, accountID: request.source.accountID, key: key)
            {
                guard generation == requestID, !Task.isCancelled else { return }
                rows.append(saved.items, total: saved.total)
                showsSavedList = true
            } else if let cached = await ScreenResponseCache.loadPage(
                LibraryTrack.self, accountID: request.source.accountID, key: "songs:\(request.sort.rawValue)"
            ) {
                guard generation == requestID, !Task.isCancelled else { return }
                rows.append(cached.items, total: cached.total)
            }
        }
        guard generation == requestID, !Task.isCancelled else { return }
        // Nothing saved for this order: the songs on the phone stand in, so they are still found from Songs.
        if rows.songs.isEmpty, rows.total == nil {
            let here = OnPhoneLibrary.shared.listedTracks(accountID: request.source.accountID)
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            if !here.isEmpty {
                rows.append(here.map { LibraryTrack(track: $0) }, total: here.count)
            }
        }
        rows.finish()
        isRefreshing = false
        isLoading = false
        hasNothingSaved = rows.songs.isEmpty && rows.total == nil
    }

    /// Saves the longer list after a further page, without holding up the next one. A list that doesn't start at
    /// the first song (a jump by letter) isn't the list to show offline, and past the most rows a saved list keeps
    /// there is nothing new to save.
    private func keepLoadedList() {
        guard let request, let total = rows.total, !rows.hasEarlier,
            rows.songs.count - 200 < SavedPages.longestListSaved
        else { return }
        let kept = rows.songs
        let accountID = request.source.accountID
        let key = SavedPages.key("songs:\(request.sort.rawValue)", libraries: request.source.musicLibraryIDs)
        Task { await SavedPages.saveList(kept, total: total, accountID: accountID, key: key) }
    }

    func loadMore(near id: String) async {
        guard rows.isNearEnd(id) else { return }
        let shown = rows.listed.count
        // A page whose songs all wait for the end of the letters brings no row that could ask for the next one.
        while true {
            let loaded = rows.end + rows.openingLoaded
            await loadPage()
            guard rows.end + rows.openingLoaded > loaded, rows.listed.count == shown, rows.hasMore, !hasError,
                !Task.isCancelled
            else { return }
        }
    }

    /// Fetches the songs before the loaded ones, for `addEarlier`; false when there are none or they didn't come.
    func fetchEarlier() async -> Bool {
        // The page after the loaded ones may be on its way.
        if waitingPage == nil, let pageTask { await pageTask.value }
        guard !Task.isCancelled else { return false }
        if waitingPage == nil { await loadPage(backwards: true) }
        return waitingPage != nil
    }

    func addEarlier() -> Bool {
        guard let page = waitingPage else { return false }
        waitingPage = nil
        rows.prepend(page.songs, from: page.start, total: page.total)
        return !page.songs.isEmpty
    }

    func loadThrough(letter: String, backwards: Bool = false) async -> LetterIndexNavigation.Target? {
        let target = await jumpTarget(letter: letter, backwards: backwards)
        #if DEBUG
        DebugIndexScrub.trace(
            "model \(letter) -> \(target?.letter ?? "nil") songs=\(rows.songs.count) first=\(rows.songs.first?.track.title ?? "-") from=\(rows.start) next=\(rows.end) opening=\(rows.openingLoaded)/\(rows.openingCount ?? -1) total=\(rows.total ?? -1) more=\(rows.hasMore) loading=\(isLoading) refreshing=\(isRefreshing) jumping=\(isJumping) error=\(hasError) sections=\(rows.sections.map { "\($0.id)\($0.songs.count)" }.joined(separator: " "))"
        )
        #endif
        return target
    }

    private func jumpTarget(letter: String, backwards: Bool) async -> LetterIndexNavigation.Target? {
        guard request?.sort == .title else { return nil }
        // Offline the index moves among the letters the saved list holds; no other page is asked for.
        if isOffline { return sectionTarget(for: letter, backwards: backwards) }
        // The letter's own section, loaded from its first song: a stray title that only files under the letter
        // doesn't count (see `holdsSection`). Without letter positions from the server there is only the title.
        let holdsLetter =
            supportsLetterOffset && letter != "#"
            ? LetterIndexNavigation.holdsSection(
                letter, titles: rows.songs.map(\.track.title), windowStart: rows.start,
                knownStart: letterOffsets[letter]
            )
            : rows.holds(letter)
        if holdsLetter { return sectionTarget(for: letter, backwards: backwards) }
        if supportsLetterOffset || letter == "#", let library {
            pageTask?.cancel()
            pageTask = nil
            let requestID = UUID()
            generation = requestID
            isJumping = true
            defer { if generation == requestID { isJumping = false } }
            isLoading = true
            // A jump that interrupts a refresh is a load of its own: its progress shows.
            isRefreshing = false
            hasError = false
            failedPage = nil
            do {
                if letter == "#" {
                    let ending = try await rowsEndingInRest(library)
                    try Task.checkCancellation()
                    guard generation == requestID else { return nil }
                    rows = ending
                    isLoading = false
                    return sectionTarget(for: letter, backwards: backwards)
                }
                var offset = try await library.songOffset(before: letter)
                if backwards, offset > 0 {
                    // A count before a missing letter lands on the next one. Inspect its neighbour to find the
                    // previous section, then load that section from its beginning rather than from its last song.
                    let neighbours = try await library.songs(sort: .title, startIndex: offset - 1, limit: 2)
                    try Task.checkCancellation()
                    guard generation == requestID else { return nil }
                    if let previous = LetterIndexNavigation.target(
                        for: letter, in: SongLetterSection.group(neighbours.songs).map(\.id),
                        backwards: true, startsAtBeginning: false
                    ), previous.letter != letter {
                        offset = try await library.songOffset(before: previous.letter)
                    }
                }
                try Task.checkCancellation()
                guard generation == requestID else { return nil }
                letterOffsets[letter] = offset
                let start = LetterIndexNavigation.pageStart(offset: offset, total: rows.total, pageSize: 200)
                let page = try await library.songs(sort: .title, startIndex: start, limit: 200)
                try Task.checkCancellation()
                guard generation == requestID else { return nil }
                // The place of A says how many songs come before the letters.
                let opening = letterOffsets["A"].flatMap { $0 <= start ? $0 : nil }
                var window = SongRows(isByTitle: true, start: start, openingCount: opening)
                window.append(page.songs, total: page.total)
                rows = window
                isLoading = false
                return sectionTarget(for: letter, backwards: backwards)
            } catch SongOffsetError.unavailable {
                guard generation == requestID else { return nil }
                isLoading = false
                guard !Task.isCancelled else { return nil }
                if letter == "#" { return sectionTarget(for: letter, backwards: backwards) }
                supportsLetterOffset = false
            } catch {
                guard generation == requestID else { return nil }
                isLoading = false
                if !Task.isCancelled { hasError = true }
                return nil
            }
        }
        if letter == "#" { return sectionTarget(for: letter, backwards: backwards) }
        // What is loaded can only lack the letter behind it, unless it was begun in the middle.
        if rows.hasEarlier {
            pageTask?.cancel()
            pageTask = nil
            generation = UUID()
            isJumping = false
            isLoading = false
            hasError = false
            // From the letters on, where their place is known: the titles before them are listed last.
            rows = SongRows(
                isByTitle: true, start: rows.openingCount ?? 0, openingCount: rows.openingCount, total: rows.total)
        }
        let generation = generation
        while rows.hasMore, !hasError, !Task.isCancelled, self.generation == generation {
            if rows.holds(letter) { break }
            let previous = rows.end
            await loadPage()
            if rows.end == previous { break }
        }
        guard self.generation == generation, !Task.isCancelled else { return nil }
        return sectionTarget(for: letter, backwards: backwards)
    }

    private func sectionTarget(for letter: String, backwards: Bool) -> LetterIndexNavigation.Target? {
        LetterIndexNavigation.target(
            for: letter, in: rows.sections.map(\.id), backwards: backwards, startsAtBeginning: !rows.hasEarlier
        )
    }

    /// The list's end with everything that files under "#", for a jump there.
    private func rowsEndingInRest(_ library: any MusicLibraryClient) async throws -> SongRows {
        let total = rows.total ?? 0
        var rest = (before: 0, after: 0)
        do {
            #if DEBUG
            if DebugIndexScrub.endsAtLastPage { throw SongOffsetError.unavailable }
            #endif
            rest = try await LibraryBrowseRequests(library: library).nonletterSongCounts()
        } catch SongOffsetError.unavailable {}
        let size = SongRows.pageSize
        let last = LetterIndexNavigation.pageStart(offset: total - rest.after, total: total, pageSize: size)
        let opening = min(rest.before, total)
        // A list with fewer letters than a page has room for those before them too.
        guard opening > 0, opening < total else {
            var ending = SongRows(isByTitle: true, start: opening > 0 ? 0 : last, openingCount: 0)
            let page = try await library.songs(sort: .title, startIndex: ending.start, limit: size)
            ending.append(page.songs, total: page.total, isPastLetters: true)
            return ending
        }
        let start = max(opening, last)
        async let page = library.songs(sort: .title, startIndex: start, limit: size)
        async let before = library.songs(sort: .title, startIndex: 0, limit: min(size, opening))
        var ending = SongRows(isByTitle: true, start: start, openingCount: opening)
        try await ending.append(page.songs, total: page.total, isPastLetters: true)
        try await ending.appendOpening(before.songs, of: opening)
        return ending
    }

    /// How many songs the server sorts before the letters; none where it can't say.
    private static func openingCount(_ library: any MusicLibraryClient) async throws -> Int {
        do {
            return try await library.musicLibrarySongCount(before: "A", atOrAfter: nil)
        } catch SongOffsetError.unavailable {
            return 0
        }
    }

    /// Reads the next of the songs the server sorts before the letters, which the rows show last.
    private static func addOpening(to rows: inout SongRows, from library: any MusicLibraryClient) async throws {
        let count = if let known = rows.openingCount { known } else { try await openingCount(library) }
        let limit = min(SongRows.pageSize, count - rows.openingLoaded)
        guard limit > 0 else { return rows.appendOpening([], of: count) }
        let page = try await library.songs(sort: .title, startIndex: rows.openingLoaded, limit: limit)
        rows.appendOpening(page.songs, of: count)
    }

    private func loadPage(backwards: Bool = false) async {
        guard !isJumping, !isOffline else { return }
        if let pageTask {
            await pageTask.value
            return
        }
        guard !isLoading else {
            if !backwards { wantsMore = true }
            return
        }
        guard backwards ? rows.hasEarlier : rows.hasMore else { return }
        wantsMore = false
        let requestID = generation
        let task = Task { await fetchPage(requestID: requestID, backwards: backwards) }
        pageTask = task
        await task.value
    }

    private func fetchPage(requestID: UUID, backwards: Bool) async {
        guard generation == requestID, !Task.isCancelled else { return }
        isRefreshing = false
        isLoading = true
        hasError = false
        failedPage = nil
        defer {
            if generation == requestID {
                isLoading = false
                pageTask = nil
            }
        }
        guard let library, let request else {
            hasError = true
            return
        }
        do {
            if !backwards, rows.reachesEnd {
                var longer = rows
                try await Self.addOpening(to: &longer, from: library)
                try Task.checkCancellation()
                guard generation == requestID else { return }
                rows = longer
                keepLoadedList()
                return
            }
            let start = backwards ? max(rows.openingCount ?? 0, rows.start - 200) : rows.end
            let limit = backwards ? rows.start - start : 200
            let page = try await library.songs(sort: request.sort, startIndex: start, limit: limit)
            try Task.checkCancellation()
            guard generation == requestID else { return }
            if backwards {
                waitingPage = (page.songs, start, page.total)
            } else {
                rows.append(page.songs, total: page.total)
                keepLoadedList()
            }
        } catch {
            guard generation == requestID, !Task.isCancelled else { return }
            hasError = true
            failedPage = backwards ? .start : .end
        }
    }
}

private struct SongsPreview: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SongsContent(
                    songs: [
                        LibraryTrack(
                            track: PlayableTrack(
                                id: "cartographer", title: "Cartographer", artist: "Juno Reyes", album: "Paper Moons",
                                duration: 224)),
                        LibraryTrack(
                            track: PlayableTrack(
                                id: "fieldwork", title: "Fieldwork", artist: "Paper Harbor", album: "Fields",
                                duration: 200)),
                        LibraryTrack(
                            track: PlayableTrack(
                                id: "kindling", title: "Kindling", artist: "The Lantern Choir", album: "Ember Season",
                                duration: 238), isExplicit: true),
                    ],
                    sections: SongLetterSection.group([
                        LibraryTrack(
                            track: PlayableTrack(
                                id: "cartographer", title: "Cartographer", artist: "Juno Reyes", album: "Paper Moons",
                                duration: 224)),
                        LibraryTrack(
                            track: PlayableTrack(
                                id: "fieldwork", title: "Fieldwork", artist: "Paper Harbor", album: "Fields",
                                duration: 200)),
                        LibraryTrack(
                            track: PlayableTrack(
                                id: "kindling", title: "Kindling", artist: "The Lantern Choir", album: "Ember Season",
                                duration: 238), isExplicit: true),
                    ]),
                    total: 1_284,
                    isLoading: false,
                    hasError: false,
                    sort: .constant(.title),
                    refresh: {},
                    retry: {},
                    loadMore: { _ in },
                    fetchEarlier: { false },
                    addEarlier: { false },
                    jump: { letter, _ in LetterIndexNavigation.Target(letter: letter, usesHeaderAnchor: letter == "C")
                    },
                    play: { _ in },
                    showsSongContextMenus: false
                )
            }
            .navigationTitle("Songs")
            .hiddenNavigationTitle()
        }
    }
}

#Preview("Songs") { SongsPreview() }

#Preview("Songs · Accessibility") {
    SongsPreview()
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}
