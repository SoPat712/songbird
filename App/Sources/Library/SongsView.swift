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
            model.request?.source.accountID == request.source.accountID && model.request?.sort == request.sort
        // Offline mode, or a server that doesn't answer: the list is what it last saved, and a song that isn't on
        // the phone keeps its row, dimmed, with its cover greyed.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        let onPhone = isOffline ? OnPhoneLibrary.shared.index(accountID: request.source.accountID) : nil

        SongsContent(
            songs: isCurrent ? model.songs : [],
            sections: isCurrent ? model.sections : [],
            total: isCurrent ? model.total : nil,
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
            loadEarlier: { await model.loadEarlier() },
            jump: { await model.loadThrough(letter: $0, backwards: $1) },
            // Reads the account and sort when tapped, so rows can keep this across redraws.
            play: { song in startPlayback(song: song, shuffle: false) },
            canShuffle: onPhone.map { !$0.isEmpty }
                ?? !(connection == nil || isPreparingPlayback || (isCurrent && model.total == 0)),
            shuffle: { startPlayback(song: nil, shuffle: true) }
        )
        .environment(\.onPhoneIndex, onPhone)
        .songSelectionHost(selection, songs: isCurrent ? model.songs : [])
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
        let loaded = model.request == request ? model.listed : []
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
        let loaded = model.request == request ? model.listed : []
        if let song, !loaded.contains(where: { $0.id == song.id }) { return }
        playbackTask?.cancel()
        let operation = UUID()
        playbackRequest = operation
        let requestToken = player.beginPlaybackRequest()
        isPreparingPlayback = true
        let context = QueueContext(kind: .songs, id: operation.uuidString, title: String(localized: "Songs"))
        let loadedOffset = model.nextStartIndex
        let loadedTotal = model.total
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
                if let song, let index = loaded.firstIndex(where: { $0.id == song.id }) {
                    player.play([song.track], context: context, requestToken: requestToken)
                    player.appendToContext(loaded.dropFirst(index + 1).map(\.track))
                    offset = loadedOffset
                    total = loadedTotal ?? offset
                    seen = Set(loaded.map(\.id))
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
                    library: library, sort: request.sort, offset: offset, total: total,
                    seen: seen, context: context, accounts: accounts, player: player, requestToken: requestToken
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
    let loadEarlier: @MainActor @Sendable () async -> Void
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
    @State private var indexedLetter = "A"
    @State private var indexInset = LetterIndexInset()
    @State private var indexTask: Task<Void, Never>?
    /// The letter the finger reached while a jump was still loading; that jump continues to it when it lands.
    @State private var pendingIndexJump: (letter: String, backwards: Bool)?
    @State private var isScrollingByHand = false

    var body: some View {
        let header = LibraryPageHeader(
            title: String(localized: "Songs"), count: total, spokenCount: total.map { HomeFormatting.songCount($0) },
            isBesideLetters: sort == .title)
        let headerHeight = LibraryPageHeader.height(titleStandsInBar: titleStandsInBar)
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        header.onGeometryChange(for: CGFloat.self) { header in
                            max(headerHeight, header.frame(in: .global).maxY - geometry.frame(in: .global).minY)
                        } action: {
                            indexInset.top = $0
                        }
                        PlaceholderReveal(isPlaceholder: songs.isEmpty && isLoading, spacing: 8) {
                            if songs.isEmpty {
                                emptyState
                                    .frame(
                                        maxWidth: .infinity, minHeight: max(0, geometry.size.height - 60),
                                        alignment: .top
                                    )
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
                                                .id(section.id)
                                                .accessibilityAddTraits(.isHeader)
                                                .revealSlot(slots[Self.headingSlotID(section.id)])
                                            ForEach(section.songs) { song in
                                                row(song).revealSlot(slots[song.id])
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
                                        ? max(32, pageMargin) : pageMargin)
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
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { previous, current in
                    if isScrollingByHand, current < previous, current < 200 {
                        Task { await loadEarlier() }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if sort == .title, !songs.isEmpty, !dynamicTypeSize.isAccessibilitySize {
                        let letter = indexedLetter
                        LetterIndexPlacement(inset: indexInset, availableHeight: geometry.size.height) { height in
                            index(proxy: proxy, height: height, letter: letter)
                        }
                        .phoneLandscapeReadingWidth(alignment: .trailing)
                        .frame(maxWidth: .infinity)
                    }
                }
                .onDisappear {
                    indexTask?.cancel()
                    indexTask = nil
                }
                .onChange(of: sort) {
                    indexTask?.cancel()
                    indexTask = nil
                    indexedLetter = "A"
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
            spokenRetryLabel: String(localized: "Try loading songs again"), retry: retry
        )
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func index(proxy: ScrollViewProxy, height: CGFloat, letter shownLetter: String) -> some View {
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
                height: height, current: shownLetter, inset: indexInset,
                select: { letter, glides in jump(to: letter, proxy: proxy, animated: glides) },
                step: { offset in
                    let current = SongLetterSection.index.firstIndex(of: indexedLetter) ?? 0
                    jump(
                        to: SongLetterSection.index[min(26, max(0, current + offset))], proxy: proxy,
                        backwards: offset < 0)
                }
            )
        }
    }

    private func jump(to letter: String, proxy: ScrollViewProxy, animated: Bool = true, backwards: Bool = false) {
        indexedLetter = letter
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
                // Let the new page's section anchors enter the view tree before scrolling.
                await Task.yield()
                guard !Task.isCancelled else { break }
                if pendingIndexJump == nil { indexedLetter = target.letter }
                withAnimation(animated && !reduceMotion ? .smooth(duration: 0.25) : nil) {
                    // The first letter is the top of the page, title and chips included.
                    proxy.scrollTo(
                        target.usesHeaderAnchor ? AnyHashable(LibraryPageHeader.topID) : AnyHashable(target.letter),
                        anchor: .top)
                }
                wanted = pendingIndexJump
            }
            indexTask = nil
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

struct SongLetterSection: Identifiable {
    let id: String
    let songs: [LibraryTrack]
    static let index = LetterIndexNavigation.letters

    static func letter(_ song: LibraryTrack) -> String { LetterIndexNavigation.letter(of: song.track.title) }

    static func group(_ songs: [LibraryTrack]) -> [Self] {
        let grouped = Dictionary(grouping: songs, by: letter)
        return index.compactMap { key in
            grouped[key].map { Self(id: key, songs: $0) }
        }
    }
}

@MainActor
@Observable
private final class SongsModel {
    private(set) var request: SongsRequest?
    private(set) var songs: [LibraryTrack] = []
    private(set) var sections: [SongLetterSection] = []
    private(set) var total: Int?
    private(set) var isLoading = true
    private(set) var hasError = false
    private(set) var isRefreshing = false
    private(set) var nextStartIndex = 0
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
    private var hasMore = true
    private var library: (any MusicLibraryClient)?
    private var browseRequests: LibraryBrowseRequests?
    private var generation = UUID()
    private var pageTask: Task<Void, Never>?
    private var firstStartIndex = 0
    private var seen: Set<String> = []
    private var grouped: [String: [LibraryTrack]] = [:]
    private var supportsLetterOffset = true
    private var isJumping = false
    /// Where each letter starts in the whole list, as the server last counted it.
    private var letterOffsets: [String: Int] = [:]

    private enum Edge { case start, end }

    /// The songs in the order the rows stand. By title the rows are grouped by the letter shown, and the server files
    /// some titles under another ("The …"), so what plays after a song follows the rows, not the server.
    var listed: [LibraryTrack] { request?.sort == .title ? sections.flatMap(\.songs) : songs }

    /// The page is on screen: its list is loaded, unless it already is.
    func show(connection: MusicAccountConnection?, request: SongsRequest, isOffline: Bool) async {
        if isLoaded, self.request == request, !isOffline, !self.isOffline {
            library = connection.map { $0.musicLibrary }
            browseRequests = connection.map { LibraryBrowseRequests(library: $0.musicLibrary) }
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
        let sameRequest =
            self.request?.source.accountID == request.source.accountID && self.request?.sort == request.sort
        self.request = request
        self.isOffline = isOffline
        // Offline the model holds no way to the server, so nothing in it can ask.
        library = isOffline ? nil : connection.map { $0.musicLibrary }
        browseRequests = isOffline ? nil : connection.map { LibraryBrowseRequests(library: $0.musicLibrary) }
        if !sameRequest {
            songs = []
            sections = []
            grouped = [:]
            seen = []
            firstStartIndex = 0
            total = nil
            nextStartIndex = 0
            hasMore = true
        }
        hasError = false
        supportsLetterOffset = !isOffline
        isJumping = false
        letterOffsets = [:]
        if isOffline {
            await showSaved(requestID: requestID, request: request)
            return
        }
        hasNothingSaved = false
        isRefreshing = total != nil
        isLoading = true
        defer { if generation == requestID { isLoading = false } }
        if songs.isEmpty,
            let cached = await ScreenResponseCache.loadPage(
                LibraryTrack.self, accountID: request.source.accountID, key: "songs:\(request.sort.rawValue)"
            )
        {
            guard generation == requestID, !Task.isCancelled else { return }
            insert(cached.items, backwards: false)
            total = cached.total
            isRefreshing = true
            nextStartIndex = cached.nextStartIndex
            hasMore = nextStartIndex < cached.total
        }
        guard generation == requestID, !Task.isCancelled else { return }
        guard let library else {
            hasError = total == nil
            return
        }
        do {
            let start = sameRequest ? firstStartIndex : 0
            let targetCount = showsSavedList ? 200 : max(200, songs.count)
            showsSavedList = false
            let first = try await library.songs(sort: request.sort, startIndex: start, limit: 200)
            try Task.checkCancellation()
            guard generation == requestID else { return }
            var freshIDs: Set<String> = []
            let firstSongs = first.songs.filter { freshIDs.insert($0.id).inserted }
            var refreshed = firstSongs
            var offset = start + first.songs.count
            var refreshedTotal = first.total
            while offset < min(start + targetCount, refreshedTotal), !first.songs.isEmpty {
                let page = try await library.songs(sort: request.sort, startIndex: offset, limit: 200)
                try Task.checkCancellation()
                guard generation == requestID else { return }
                refreshed.append(contentsOf: page.songs.filter { freshIDs.insert($0.id).inserted })
                refreshedTotal = page.total
                offset += page.songs.count
                if page.songs.isEmpty { break }
            }
            if songs != refreshed {
                songs = []
                sections = []
                grouped = [:]
                seen = []
                insert(refreshed, backwards: false)
            }
            firstStartIndex = start
            nextStartIndex = offset
            total = refreshedTotal
            hasMore = !refreshed.isEmpty && offset < refreshedTotal
            isLoaded = true
            if start == 0 {
                await ScreenResponseCache.savePage(
                    firstSongs, total: first.total, nextStartIndex: first.songs.count,
                    accountID: request.source.accountID, key: "songs:\(request.sort.rawValue)")
                // Everything loaded, not the first page alone, is kept where iOS doesn't purge it, for offline.
                await SavedPages.saveList(
                    refreshed, total: refreshedTotal, accountID: request.source.accountID,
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
        if songs.isEmpty {
            isLoading = true
            let key = SavedPages.key("songs:\(request.sort.rawValue)", libraries: request.source.musicLibraryIDs)
            if case .saved(let saved) = await SavedPages.list(
                LibraryTrack.self, accountID: request.source.accountID, key: key)
            {
                guard generation == requestID, !Task.isCancelled else { return }
                insert(saved.items, backwards: false)
                total = saved.total
                showsSavedList = true
            } else if let cached = await ScreenResponseCache.loadPage(
                LibraryTrack.self, accountID: request.source.accountID, key: "songs:\(request.sort.rawValue)"
            ) {
                guard generation == requestID, !Task.isCancelled else { return }
                insert(cached.items, backwards: false)
                total = cached.total
            }
        }
        guard generation == requestID, !Task.isCancelled else { return }
        // Nothing saved for this order: the songs on the phone stand in, so they are still found from Songs.
        if songs.isEmpty, total == nil {
            let here = OnPhoneLibrary.shared.listedTracks(accountID: request.source.accountID)
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            if !here.isEmpty {
                insert(here.map { LibraryTrack(track: $0) }, backwards: false)
                total = here.count
            }
        }
        hasMore = false
        isRefreshing = false
        isLoading = false
        hasNothingSaved = songs.isEmpty && total == nil
    }

    /// Saves the longer list after a further page, without holding up the next one. A list that doesn't start at
    /// the first song (a jump by letter) isn't the list to show offline, and past the most rows a saved list keeps
    /// there is nothing new to save.
    private func keepLoadedList() {
        guard let request, let total, firstStartIndex == 0, songs.count - 200 < SavedPages.longestListSaved else {
            return
        }
        let kept = songs
        let accountID = request.source.accountID
        let key = SavedPages.key("songs:\(request.sort.rawValue)", libraries: request.source.musicLibraryIDs)
        Task { await SavedPages.saveList(kept, total: total, accountID: accountID, key: key) }
    }

    func loadMore(near id: String) async {
        guard songs.suffix(20).contains(where: { $0.id == id }) else { return }
        await loadPage()
    }

    func loadEarlier() async {
        await loadPage(backwards: true)
    }

    func loadThrough(letter: String, backwards: Bool = false) async -> LetterIndexNavigation.Target? {
        let target = await jumpTarget(letter: letter, backwards: backwards)
        #if DEBUG
        DebugIndexScrub.trace(
            "model \(letter) -> \(target?.letter ?? "nil") songs=\(songs.count) first=\(songs.first?.track.title ?? "-") from=\(firstStartIndex) next=\(nextStartIndex) total=\(total ?? -1) more=\(hasMore) loading=\(isLoading) refreshing=\(isRefreshing) jumping=\(isJumping) error=\(hasError) sections=\(sections.map { "\($0.id)\($0.songs.count)" }.joined(separator: " "))"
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
            supportsLetterOffset
            ? LetterIndexNavigation.holdsSection(
                letter, titles: songs.map(\.track.title), windowStart: firstStartIndex,
                knownStart: letterOffsets[letter]
            )
            : sections.contains(where: { $0.id == letter })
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
                var offset: Int
                if letter == "#", let browseRequests {
                    do {
                        #if DEBUG
                        if DebugIndexScrub.endsAtLastPage { throw SongOffsetError.unavailable }
                        #endif
                        offset = try await browseRequests.nonletterSongOffset(total: total ?? 0) ?? (total ?? 0)
                    } catch SongOffsetError.unavailable {
                        offset = total ?? 0
                    }
                } else {
                    offset = try await library.songOffset(before: letter)
                }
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
                let start = LetterIndexNavigation.pageStart(offset: offset, total: total, pageSize: 200)
                let page = try await library.songs(sort: .title, startIndex: start, limit: 200)
                try Task.checkCancellation()
                guard generation == requestID else { return nil }
                songs = []
                sections = []
                grouped = [:]
                seen = []
                firstStartIndex = start
                nextStartIndex = start + page.songs.count
                total = page.total
                hasMore = !page.songs.isEmpty && nextStartIndex < page.total
                insert(page.songs, backwards: false)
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
        if firstStartIndex > 0 {
            pageTask?.cancel()
            pageTask = nil
            generation = UUID()
            isJumping = false
            isLoading = false
            hasError = false
            songs = []
            sections = []
            grouped = [:]
            seen = []
            firstStartIndex = 0
            nextStartIndex = 0
            hasMore = true
        }
        let generation = generation
        while hasMore, !hasError, !Task.isCancelled, self.generation == generation {
            if grouped[letter] != nil { break }
            let previous = nextStartIndex
            await loadPage()
            if nextStartIndex == previous { break }
        }
        guard self.generation == generation, !Task.isCancelled else { return nil }
        return sectionTarget(for: letter, backwards: backwards)
    }

    private func sectionTarget(for letter: String, backwards: Bool) -> LetterIndexNavigation.Target? {
        LetterIndexNavigation.target(
            for: letter, in: sections.map(\.id), backwards: backwards, startsAtBeginning: firstStartIndex == 0
        )
    }

    private func insert(_ batch: [LibraryTrack], backwards: Bool) {
        let added = batch.filter { seen.insert($0.id).inserted }
        if backwards { songs.insert(contentsOf: added, at: 0) } else { songs.append(contentsOf: added) }
        if request?.sort == .title {
            let additions = Dictionary(grouping: added, by: SongLetterSection.letter)
            for (letter, songs) in additions {
                if backwards {
                    grouped[letter, default: []].insert(contentsOf: songs, at: 0)
                } else {
                    grouped[letter, default: []].append(contentsOf: songs)
                }
            }
            sections = SongLetterSection.index.compactMap { key in
                grouped[key].map { SongLetterSection(id: key, songs: $0) }
            }
        }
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
        guard backwards ? firstStartIndex > 0 : hasMore else { return }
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
            let start = backwards ? max(0, firstStartIndex - 200) : nextStartIndex
            let limit = backwards ? firstStartIndex - start : 200
            let page = try await library.songs(sort: request.sort, startIndex: start, limit: limit)
            try Task.checkCancellation()
            guard generation == requestID else { return }
            insert(page.songs, backwards: backwards)
            total = page.total
            if backwards {
                firstStartIndex = page.songs.isEmpty ? 0 : start
            } else {
                nextStartIndex += page.songs.count
                hasMore = !page.songs.isEmpty && nextStartIndex < page.total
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
                                id: "fieldwork", title: "Fieldwork", artist: "Low Hum", album: "Fields", duration: 200)),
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
                                id: "fieldwork", title: "Fieldwork", artist: "Low Hum", album: "Fields", duration: 200)),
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
                    loadEarlier: {},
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
