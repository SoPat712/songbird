import DesignSystem
import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct ArtistsView: View {
    @Environment(AccountManager.self) private var accounts
    @AppStorage("library.artists.sort") private var sortValue = ArtistSort.name.rawValue
    @State private var model = ArtistsModel()
    @State private var downloads = DownloadManager.shared

    private var sort: Binding<ArtistSort> {
        Binding(
            get: { ArtistSort(rawValue: sortValue) ?? .name },
            set: { sortValue = $0.rawValue }
        )
    }

    var body: some View {
        let connection = accounts.currentMusicConnection
        // Offline mode, or a server that doesn't answer: the list is what it last saved, and an artist with nothing
        // on the phone keeps their picture, greyed.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        let request = ArtistsRequest(
            source: LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection),
            sort: sort.wrappedValue, isOffline: isOffline
        )

        let isCurrent = model.source?.accountID == request.source.accountID && model.sort == request.sort

        ArtistsContent(
            artists: isCurrent ? model.artists : [],
            cachedSections: isCurrent ? model.sections : [],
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
                    await model.refresh()
                }
            },
            retry: { await model.retry() }
        )
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: request.source.accountID) : nil)
        .task(id: request) {
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            await model.load(connection: connection, sort: request.sort, source: request.source, isOffline: isOffline)
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("artists") }
            #endif
        }
    }
}

struct ArtistsContent: View {
    let artists: [ArtistSummary]
    var cachedSections: [ArtistLetterSection]? = nil
    let total: Int?
    let isLoading: Bool
    let hasError: Bool
    /// Offline with no list ever saved: the rows keep their shape, drawn empty and still.
    var hasNothingSaved = false
    @Binding var sort: ArtistSort
    let refresh: @MainActor @Sendable () async -> Void
    let retry: @MainActor @Sendable () async -> Void
    @Environment(\.widePage) private var widePage
    @Environment(\.titleStandsInBar) private var titleStandsInBar
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var indexedLetter = "A"
    @State private var indexInset = LetterIndexInset()
    @State private var preparedSections: [ArtistLetterSection] = []

    private var sections: [ArtistLetterSection] { cachedSections ?? preparedSections }

    var body: some View {
        let header = LibraryPageHeader(
            title: String(localized: "Artists"), count: total, spokenCount: spokenCount, isBesideLetters: sort == .name)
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

                        PlaceholderReveal(isPlaceholder: artists.isEmpty && isLoading, spacing: 8) {
                            if artists.isEmpty {
                                firstPageState
                                    .fillsLibraryPage(height: geometry.size.height, alignment: .top)
                                    .revealSlot(0)
                            } else {
                                artistRows
                                if isLoading {
                                    MoreRowsLoading(spokenLabel: String(localized: "Loading more artists"))
                                } else if hasError {
                                    InlineLoadError(
                                        message: String(localized: "Couldn't load artists"),
                                        spokenRetryLabel: String(localized: "Try loading artists again"), retry: retry
                                    )
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .transition(.opacity)
                                }
                            }
                        } placeholder: {
                            VStack(alignment: .leading, spacing: 0) {
                                if sort == .name {
                                    // Room for the first letter's heading, so the rows land where the artists will.
                                    Text(verbatim: "A")
                                        .font(.footnote.bold())
                                        .padding(.bottom, 4)
                                        .hidden()
                                }
                                ShimmerSkeleton(
                                    layout: .artists, showsTitle: false, firstSlot: sort == .name ? 1 : 0,
                                    wideCount: 24, opensPages: true)
                            }
                            .padding(.leading, pageMargin)
                            .padding(.trailing, widePage == nil ? pageMargin : wideRowEnd)
                            .accessibilityLabel("Loading artists")
                        }
                    }
                    .padding(.bottom, 20)
                    .pageReadingWidth()
                }
                .libraryTitleInBar(header)
                .refreshesItself(automatically: artists.count <= QuietRefreshRule.longestListReloaded) {
                    await refresh()
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { sortMenu(proxy: proxy) }
                }
                .onChange(of: sections.map(\.id), initial: true) {
                    if !sections.contains(where: { $0.id == indexedLetter }) {
                        indexedLetter = sections.first?.id ?? "A"
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if sort == .name, !artists.isEmpty, !dynamicTypeSize.isAccessibilitySize {
                        let letter = indexedLetter
                        LetterIndexPlacement(inset: indexInset, availableHeight: geometry.size.height) { height in
                            letterIndex(proxy: proxy, height: height, letter: letter)
                        }
                        .pageReadingWidth(alignment: .trailing)
                    }
                }
            }
        }
        .task {
            guard cachedSections == nil else { return }
            let artists = artists
            let task = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return [ArtistLetterSection]() }
                return ArtistLetterSection.group(artists)
            }
            let updated = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            if !Task.isCancelled { preparedSections = updated }
        }
    }

    private var spokenCount: String? {
        total.map { String(AttributedString(localized: "^[\($0) artist](inflect: true)").characters) }
    }

    private func sortMenu(proxy: ScrollViewProxy) -> some View {
        LibrarySortMenu(
            "Sort artists",
            currentChoice: sort == .name
                ? String(localized: "Name", comment: "Library sort order.")
                : String(localized: "Recently added", comment: "Library sort order.")
        ) {
            Picker("Sort artists", selection: $sort) {
                Text("Name", comment: "Library sort order.").tag(ArtistSort.name)
                Text("Recently added").tag(ArtistSort.recentlyAdded)
            }
            if dynamicTypeSize.isAccessibilitySize, sort == .name, !artists.isEmpty {
                Menu("Jump to Letter") {
                    ForEach(sections) { section in
                        Button("Jump to \(section.id)") { jump(to: section.id, proxy: proxy) }
                    }
                }
                .accessibilityLabel("Jump to Letter")
            }
        }
    }

    @ViewBuilder
    private var artistRows: some View {
        if widePage == nil { phoneRows } else { wideRows }
    }

    /// The artists side by side under their letter, which has a row of its own across the page.
    private var wideRows: some View {
        let slots = revealSlots
        return OpeningRows {
            if sort == .name {
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    Section {
                        ForEach(section.artists) { artist in
                            ArtistLibraryRow(artist: artist, leadingPadding: 0, trailingPadding: 0)
                                .revealSlot(slots[artist.id])
                        }
                    } header: {
                        letterHeading(section.id)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, index == 0 ? 0 : 10)
                            .padding(.bottom, 4)
                            .id(section.id)
                            .accessibilityAddTraits(.isHeader)
                            .revealSlot(slots[Self.headingSlotID(section.id)])
                    }
                }
            } else {
                ForEach(artists) { artist in
                    ArtistLibraryRow(artist: artist, leadingPadding: 0, trailingPadding: 0)
                        .revealSlot(slots[artist.id])
                }
            }
        }
        .padding(.leading, pageMargin)
        .padding(.trailing, wideRowEnd)
    }

    /// The letters at the edge need 32 points.
    private var wideRowEnd: CGFloat {
        sort == .name && !dynamicTypeSize.isAccessibilitySize ? max(32, pageMargin) : pageMargin
    }

    private func letterHeading(_ letter: String) -> some View {
        Text(letter)
            .font(.footnote.bold())
            .foregroundStyle(.secondary)
    }

    private var phoneRows: some View {
        let slots = revealSlots
        return LazyVStack(alignment: .leading, spacing: 0) {
            if sort == .name {
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    letterHeading(section.id)
                        .padding(.leading, 16)
                        .padding(.trailing, 44)
                        .padding(.top, index == 0 ? 0 : 10)
                        .padding(.bottom, 4)
                        .id(section.id)
                        .accessibilityAddTraits(.isHeader)
                        .revealSlot(slots[Self.headingSlotID(section.id)])
                    ForEach(section.artists) { artist in
                        ArtistLibraryRow(artist: artist, trailingPadding: 32)
                            .revealSlot(slots[artist.id])
                    }
                }
            } else {
                ForEach(artists) { artist in
                    ArtistLibraryRow(artist: artist, trailingPadding: 16)
                        .revealSlot(slots[artist.id])
                }
            }
        }
    }

    private static func headingSlotID(_ letter: String) -> String { "heading:\(letter)" }

    /// Slots for the rows that can be on screen when the first artists arrive, headings included.
    private var revealSlots: PlaceholderRevealSlots<String> {
        let timing = PlaceholderRevealTiming.standard
        let visible = timing.lastStaggeredSlot + 1
        guard sort == .name else { return timing.slots(for: artists.prefix(visible).map(\.id)) }
        return timing.slots(
            for: sections.lazy.flatMap { section in
                [Self.headingSlotID(section.id)] + section.artists.prefix(visible).map(\.id)
            })
    }

    @ViewBuilder
    private func letterIndex(proxy: ScrollViewProxy, height: CGFloat, letter shownLetter: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            Menu {
                ForEach(sections) { section in
                    Button("Jump to \(section.id)") { jump(to: section.id, proxy: proxy) }
                }
            } label: {
                Text("A–Z")
                    .font(.footnote.bold())
                    .foregroundStyle(SongbirdColor.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Jump to Letter")
        } else {
            LetterIndexBar(
                height: height, current: shownLetter, inset: indexInset, available: Set(sections.map(\.id)),
                select: { letter, glides in jump(to: letter, proxy: proxy, animated: glides) },
                step: { offset in
                    guard !sections.isEmpty else { return }
                    let current = sections.firstIndex { $0.id == indexedLetter } ?? 0
                    jump(to: sections[min(sections.count - 1, max(0, current + offset))].id, proxy: proxy)
                }
            )
        }
    }

    private func jump(to letter: String, proxy: ScrollViewProxy, animated: Bool = true) {
        let order = ArtistLetterSection.index
        let target =
            sections.first { section in
                (order.firstIndex(of: section.id) ?? 26) >= (order.firstIndex(of: letter) ?? 26)
            } ?? sections.last
        guard let target else { return }
        indexedLetter = target.id
        withAnimation(animated && !reduceMotion ? .smooth(duration: 0.25) : nil) {
            // The first letter is the top of the page, title and chips included, rather than the chips half
            // hidden under the top bar.
            if target.id == sections.first?.id {
                proxy.scrollTo(LibraryPageHeader.topID, anchor: .top)
            } else {
                proxy.scrollTo(target.id, anchor: .top)
            }
        }
    }

    @ViewBuilder
    private var firstPageState: some View {
        if isLoading {
            // The placeholder stands in while the first page loads.
        } else if hasNothingSaved {
            SavedPagePlaceholder(layout: .artists)
                .padding(.horizontal, pageMargin)
        } else if hasError {
            PageLoadError(
                title: String(localized: "Couldn't load artists"),
                spokenRetryLabel: String(localized: "Try loading artists again"), retry: retry
            )
        } else {
            ContentUnavailableView("No artists yet", systemImage: "person")
        }
    }

}

private struct ArtistLibraryRow: View {
    let artist: ArtistSummary
    var leadingPadding: CGFloat = 16
    let trailingPadding: CGFloat
    @Environment(\.onPhoneIndex) private var onPhone

    var body: some View {
        let counts = ArtistFormatting.counts(artist)
        NavigationLink(value: AnyHashable(artist)) {
            OpeningRowLabel(
                title: MediaTitleFormatting.artist(artist.name), subtitle: counts, isRound: true, showsDivider: true,
                trailingInset: trailingPadding
            ) {
                ArtworkImage(url: artist.artworkURL, cornerRadius: 24, placeholder: .person)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, leadingPadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [MediaTitleFormatting.artist(artist.name), counts].filter { !$0.isEmpty }.joined(separator: ", ")
        )
        .accessibilityHint("Open artist")
        .offlineDimmed(onPhone.map { !$0.holds(artist: artist) } ?? false, opening: AnyHashable(artist))
    }
}

private struct ArtistsRequest: Hashable {
    let source: LibrarySourceID
    let sort: ArtistSort
    /// Whether the list is drawn from what it saved; a change loads again.
    let isOffline: Bool
}

@MainActor
@Observable
private final class ArtistsModel {
    private(set) var artists: [ArtistSummary] = []
    private(set) var sections: [ArtistLetterSection] = []
    private(set) var total: Int?
    private(set) var isLoading = true
    private(set) var hasError = false
    private(set) var isRefreshing = false
    private(set) var source: LibrarySourceID?
    /// Offline with no list ever saved for this order.
    private(set) var hasNothingSaved = false
    private var isOffline = false
    private var library: (any MusicLibraryClient)?
    private(set) var sort = ArtistSort.name
    private var generation = UUID()
    private var nextStartIndex = 0

    func load(connection: MusicAccountConnection?, sort: ArtistSort, source: LibrarySourceID, isOffline: Bool) async {
        let request = UUID()
        generation = request
        // Offline the model holds no way to the server, so nothing in it can ask.
        library = isOffline ? nil : connection.map { $0.musicLibrary }
        self.isOffline = isOffline
        if self.source?.accountID != source.accountID || self.sort != sort {
            artists = []
            sections = []
            total = nil
        }
        self.source = source
        self.sort = sort
        if isOffline {
            await showSaved(request: request, sort: sort, source: source)
            return
        }
        hasNothingSaved = false
        isRefreshing = total != nil
        isLoading = true
        if artists.isEmpty,
            let cached = await ScreenResponseCache.loadPage(
                ArtistSummary.self, accountID: source.accountID, key: "artists:\(sort.rawValue)"
            )
        {
            guard generation == request, !Task.isCancelled else { return }
            await present(cached.items, request: request)
            guard generation == request, !Task.isCancelled else { return }
            total = cached.total
            isRefreshing = true
        }
        guard generation == request, !Task.isCancelled else { return }
        await refresh()
    }

    /// The list as it was last saved, with the server asked nothing: how Artists is shown in Offline mode and
    /// while the server doesn't answer. What the page already holds stays as it is.
    private func showSaved(request: UUID, sort: ArtistSort, source: LibrarySourceID) async {
        hasError = false
        if artists.isEmpty {
            isLoading = true
            let key = SavedPages.key("artists:\(sort.rawValue)", libraries: source.musicLibraryIDs)
            if case .saved(let saved) = await SavedPages.list(ArtistSummary.self, accountID: source.accountID, key: key)
            {
                guard generation == request, !Task.isCancelled else { return }
                await present(saved.items, request: request)
                guard generation == request, !Task.isCancelled else { return }
                total = saved.total
            } else if let cached = await ScreenResponseCache.loadPage(
                ArtistSummary.self, accountID: source.accountID, key: "artists:\(sort.rawValue)"
            ) {
                guard generation == request, !Task.isCancelled else { return }
                await present(cached.items, request: request)
                guard generation == request, !Task.isCancelled else { return }
                total = cached.total
            }
        }
        guard generation == request, !Task.isCancelled else { return }
        // Nothing saved for this order: the artists with songs on the phone stand in.
        if artists.isEmpty, total == nil {
            let here = OnPhoneLibrary.shared.artists(accountID: source.accountID)
            if !here.isEmpty {
                await present(here, request: request)
                guard generation == request, !Task.isCancelled else { return }
                total = here.count
            }
        }
        isRefreshing = false
        isLoading = false
        hasNothingSaved = artists.isEmpty && total == nil
    }

    func refresh() async {
        // Offline the list is what it saved; a retry or a quiet reload asks nothing.
        guard !isOffline else { return }
        isRefreshing = total != nil
        generation = UUID()
        nextStartIndex = 0
        await loadRemaining(replacing: true)
    }

    func retry() async {
        guard !isLoading, !isOffline else { return }
        await loadRemaining(replacing: nextStartIndex == 0)
    }

    private func loadRemaining(replacing: Bool) async {
        let request = generation
        let requestedSort = sort
        let accountID = source?.accountID
        let libraries = source?.musicLibraryIDs
        isLoading = true
        hasError = false
        defer {
            if generation == request { isLoading = false }
        }
        guard let library else {
            hasError = total == nil
            return
        }
        do {
            var refreshed = replacing ? [] : artists
            repeat {
                try Task.checkCancellation()
                let page = try await library.artists(sort: requestedSort, startIndex: nextStartIndex, limit: 200)
                try Task.checkCancellation()
                guard generation == request else { return }
                var seen = Set(refreshed.map(\.id))
                refreshed.append(contentsOf: page.artists.filter { seen.insert($0.id).inserted })
                if refreshed.count >= artists.count, artists != refreshed {
                    await present(refreshed, request: request)
                    guard generation == request, !Task.isCancelled else { return }
                }
                total = page.total
                if nextStartIndex == 0 {
                    await ScreenResponseCache.savePage(
                        refreshed, total: page.total, nextStartIndex: page.artists.count,
                        accountID: source?.accountID, key: "artists:\(requestedSort.rawValue)")
                    guard generation == request, !Task.isCancelled else { return }
                }
                nextStartIndex += page.artists.count
                if page.artists.isEmpty { break }
            } while nextStartIndex < (total ?? 0)
            if artists != refreshed { await present(refreshed, request: request) }
            guard generation == request, !Task.isCancelled else { return }
            // The whole list, not its first page alone, is kept where iOS doesn't purge it, for offline.
            await SavedPages.saveList(
                refreshed, total: total ?? refreshed.count, accountID: accountID,
                key: SavedPages.key("artists:\(requestedSort.rawValue)", libraries: libraries)
            )
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
        }
    }

    private func present(_ updated: [ArtistSummary], request: UUID) async {
        let usesSections = sort == .name
        let task = Task.detached(priority: .userInitiated) {
            guard usesSections, !Task.isCancelled else { return [ArtistLetterSection]() }
            return ArtistLetterSection.group(updated)
        }
        let sections = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard generation == request, !Task.isCancelled else { return }
        artists = updated
        self.sections = sections
    }
}
