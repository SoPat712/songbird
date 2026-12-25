import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Library · Playlists, with the pinned grid on top.
struct PlaylistsView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(BrowseRouter.self) private var router
    @Environment(PinnedPlaylists.self) private var pins
    @AppStorage("library.playlists.sort") private var sortValue = PlaylistSort.recentlyAdded.rawValue
    @State private var playlists: [PlaylistSummary] = []
    @State private var isLoading = true
    @State private var isCreating = false
    @State private var hasError = false
    @State private var showsNewPlaylist = false
    @State private var showsCreateError = false
    @State private var name = ""
    @State private var generation = UUID()
    @State private var loadedSource: LibrarySourceID?
    @State private var hasSnapshot = false
    /// Offline with no list of playlists ever saved.
    @State private var hasNothingSaved = false
    @State private var sorted = SortedPlaylists()
    @State private var downloads = DownloadManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sort: PlaylistSort { PlaylistSort(rawValue: sortValue) ?? .recentlyAdded }

    /// A playlist hidden from its menu leaves at once, before the list reloads.
    private var sortedPlaylists: [PlaylistSummary] {
        let hidden = accounts.hiddenPlaylists.ids(for: accounts.currentAccountId)
        let playlists = sorted.playlists(playlists, by: sort)
        return hidden.isEmpty ? playlists : playlists.filter { !hidden.contains($0.id) }
    }

    var body: some View {
        let source = accounts.currentLibrarySource
        // Offline mode, or a server that doesn't answer: the list is what it last saved, and a playlist that wasn't
        // downloaded keeps its cover, greyed.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        PlaylistsContent(
            allPlaylists: loadedSource?.accountID == source.accountID ? sortedPlaylists : [],
            isLoading: loadedSource?.accountID != source.accountID || (isLoading && !hasSnapshot),
            hasError: loadedSource?.accountID == source.accountID && hasError,
            hasNothingSaved: loadedSource?.accountID == source.accountID && isOffline && hasNothingSaved,
            canCreate: !isCreating && !isOffline && accounts.currentMusicConnection != nil,
            newPlaylist: {
                name = ""
                showsNewPlaylist = true
            },
            retry: { await load() },
            supportsEditing: accounts.musicFeatures.showsPlaylistEditing
        )
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil)
        .tint(SongbirdColor.accent)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                LibrarySortMenu("Sort playlists", currentChoice: sort.title) {
                    Picker("Sort playlists", selection: $sortValue) {
                        ForEach(PlaylistSort.allCases, id: \.self) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                }
                if accounts.musicFeatures.showsPlaylistEditing {
                    Button {
                        name = ""
                        showsNewPlaylist = true
                    } label: {
                        Image(systemName: "plus")
                            .accessibilityHidden(true)
                    }
                    .disabled(isCreating || isOffline || accounts.currentMusicConnection == nil)
                    .accessibilityLabel("New playlist")
                }
            }
        }
        .alert("New Playlist", isPresented: $showsNewPlaylist) {
            TextField("Name", text: $name)
                .textInputAutocapitalization(.words)
                .accessibilityLabel("Playlist name")
            Button("Cancel", role: .cancel) {}
            Button("Create") { create() }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Couldn't create playlist", isPresented: $showsCreateError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .task(id: PlaylistsLoad(source: source, isOffline: isOffline)) {
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            isCreating = false
            showsNewPlaylist = false
            showsCreateError = false
            pins.use(accounts)
            await load()
            guard !Task.isCancelled else { return }
            // The pins the phone holds are shown as they are; their sync with the server waits for it.
            if !isOffline { await pins.refresh() }
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("playlists") }
            #endif
        }
        .refreshesItself {
            // Offline, a pull looks for the server again; the list loads by itself once it answers.
            if isOffline {
                await OfflinePages.lookForServer(accounts: accounts, downloads: downloads)
            } else {
                await load()
                await pins.refresh()
            }
        }
        // A playlist renamed or deleted on its own page: a deleted one leaves at once, then the names load again.
        .onChange(of: PlaylistListChanges.shared.revision) {
            let deleted = PlaylistListChanges.shared.deletedIDs
            playlists.removeAll { deleted.contains($0.id) }
            Task { await load() }
        }
        // A playlist brought back from Settings returns with the next list.
        .onChange(of: accounts.hiddenPlaylists.ids(for: accounts.currentAccountId)) { hidden, now in
            guard !hidden.isSubset(of: now) else { return }
            Task { await load() }
        }
    }

    private func load() async {
        let request = UUID()
        generation = request
        let source = accounts.currentLibrarySource
        if loadedSource?.accountID != source.accountID {
            playlists = []
            hasSnapshot = false
        }
        loadedSource = source
        isLoading = true
        hasError = false
        defer { if generation == request { isLoading = false } }
        if playlists.isEmpty,
            let cached = await ScreenResponseCache.load(
                [PlaylistSummary].self, accountID: source.accountID, key: "playlists")
        {
            guard generation == request, !Task.isCancelled else { return }
            // A copy from before a delete on this phone would bring the playlist back until the server answers.
            playlists = cached.filter { !PlaylistListChanges.shared.deletedIDs.contains($0.id) }
            hasSnapshot = true
        }
        guard generation == request, !Task.isCancelled else { return }
        let savedKey = SavedPages.key("playlists", libraries: source.musicLibraryIDs)
        if OfflinePages.isOffline(accounts: accounts, downloads: downloads) {
            // The list as it was last saved, with the server asked nothing. Where the cache has no copy, the one
            // in Application Support, which iOS doesn't purge.
            if playlists.isEmpty,
                let saved = await SavedPages.page([PlaylistSummary].self, accountID: source.accountID, key: savedKey)
                    .value
            {
                guard generation == request, !Task.isCancelled else { return }
                playlists = saved.filter { !PlaylistListChanges.shared.deletedIDs.contains($0.id) }
                hasSnapshot = true
            }
            // Nothing saved: the playlists downloaded whole stand in, so they are still found from Playlists.
            if playlists.isEmpty, !hasSnapshot {
                playlists = OnPhoneLibrary.shared.playlists(accountID: source.accountID, downloads: downloads)
            }
            hasNothingSaved = playlists.isEmpty && !hasSnapshot
            return
        }
        hasNothingSaved = false
        guard let connection = accounts.currentMusicConnection else {
            hasError = true
            return
        }
        do {
            let loaded = try await connection.musicLibrary.playlists { @MainActor checking in
                // With nothing showing yet, every playlist shows while the music library filter checks them.
                guard generation == request, !hasSnapshot, !Task.isCancelled else { return }
                playlists = checking
                hasSnapshot = true
            }
            try Task.checkCancellation()
            guard generation == request,
                source == accounts.currentLibrarySource
            else { return }
            if playlists != loaded {
                // The ones the filter hides fade out of a list already showing.
                if !connection.musicLibraryIds.isEmpty, !playlists.isEmpty, !reduceMotion {
                    withAnimation(SongbirdMotion.large) { playlists = loaded }
                } else {
                    playlists = loaded
                }
            }
            hasSnapshot = true
            await ScreenResponseCache.save(loaded, accountID: source.accountID, key: "playlists")
            await SavedPages.save(loaded, accountID: source.accountID, key: savedKey)
            SiriVocabulary.playlistsLoaded(loaded, accountID: source.accountID)
        } catch {
            guard generation == request, !Task.isCancelled,
                source == accounts.currentLibrarySource
            else { return }
            hasError = true
        }
    }

    private func create() {
        guard !OfflinePages.isOffline(accounts: accounts, downloads: downloads) else { return }
        guard accounts.musicFeatures.showsPlaylistEditing, !isCreating, let connection = accounts.currentMusicConnection
        else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
        isCreating = true
        Task { @MainActor in
            do {
                // Only a list read from the server just now tells a playlist this makes from one that was there.
                let known = isLoading || hasError ? nil : Set(playlists.map(\.id))
                let library = connection.musicLibrary
                let playlist = try await PlaylistCreation.shared.create(
                    named: trimmed, accountID: source.accountID, known: known,
                    list: { try await library.playlists() },
                    make: { try await library.createPlaylist(named: trimmed, itemIds: []) }
                ).playlist
                guard source.accountID == accounts.currentAccountId else { return }
                isCreating = false
                playlists.removeAll { $0.id == playlist.id }
                playlists.insert(playlist, at: 0)
                router.show(playlist)
            } catch {
                guard source.accountID == accounts.currentAccountId else { return }
                isCreating = false
                showsCreateError = true
            }
        }
    }
}

/// What the page loads for: its source, and whether the server may be asked. A change of either loads again.
private struct PlaylistsLoad: Hashable {
    let source: LibrarySourceID
    let isOffline: Bool
}

/// The last sorted list, so redraws reuse it until the playlists or the order change.
@MainActor
private final class SortedPlaylists {
    private var input: [PlaylistSummary] = []
    private var sort: PlaylistSort?
    private var output: [PlaylistSummary] = []

    func playlists(_ playlists: [PlaylistSummary], by sort: PlaylistSort) -> [PlaylistSummary] {
        if sort == self.sort, playlists == input { return output }
        input = playlists
        self.sort = sort
        output = playlists.sorted { lhs, rhs in
            switch sort {
            case .recentlyAdded:
                if lhs.dateCreated != rhs.dateCreated {
                    return (lhs.dateCreated ?? .distantPast) > (rhs.dateCreated ?? .distantPast)
                }
            case .name:
                let order = lhs.name.localizedStandardCompare(rhs.name)
                if order != .orderedSame { return order == .orderedAscending }
            }
            return lhs.id < rhs.id
        }
        return output
    }
}

private struct PlaylistsContent: View {
    /// Every playlist shown; allstarr's feeds and followed playlists get sections of their own, and its mixes live
    /// in For You.
    let allPlaylists: [PlaylistSummary]
    let isLoading: Bool
    let hasError: Bool
    /// Offline with no list ever saved: the rows keep their shape, drawn empty and still.
    var hasNothingSaved = false
    let canCreate: Bool
    let newPlaylist: () -> Void
    let retry: @MainActor @Sendable () async -> Void
    var supportsEditing = true
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onPhoneIndex) private var onPhone

    /// The listener's own playlists, and everything on plain Jellyfin. A pinned playlist shows only in the pinned
    /// grid, never a second time in the list under it.
    private var playlists: [PlaylistSummary] { unpinned.filter { $0.source == nil } }
    private var feeds: [PlaylistSummary] { unpinned.filter { $0.source == .feed } }
    private var followed: [PlaylistSummary] { unpinned.filter { $0.source == .followed } }
    private var unpinned: [PlaylistSummary] { allPlaylists.filter { !pins.isPinned($0.id) } }

    var body: some View {
        GeometryReader { page(height: $0.size.height) }
            .background(Color(.systemBackground))
    }

    private func page(height: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                LibraryPageHeader(
                    // No count over empty places: offline with nothing saved, "0" said the listener had none.
                    title: String(localized: "Playlists"),
                    count: (isLoading || hasNothingSaved) && allPlaylists.isEmpty ? nil : allPlaylists.count,
                    spokenCount: PlaylistFormatting.playlists(allPlaylists.count)
                )
                PinnedPlaylistsGrid()
                if !pins.pins.isEmpty, !playlists.isEmpty {
                    sectionTitle(String(localized: "All playlists"))
                }
                PlaceholderReveal(isPlaceholder: isLoading && allPlaylists.isEmpty, spacing: 0) {
                    playlistRows(playlists)
                    if !feeds.isEmpty {
                        section(
                            String(
                                localized: "Feeds", comment: "Library playlists made by a service for the listener."),
                            feeds)
                    }
                    if !followed.isEmpty {
                        section(
                            String(
                                localized: "Followed",
                                comment: "Library playlists by other people that the listener follows."), followed)
                    }
                    if hasError {
                        // A failed refresh leaves the list up, with a quiet line under it.
                        Group {
                            if allPlaylists.isEmpty {
                                errorState
                            } else {
                                InlineLoadError(
                                    message: String(localized: "Couldn't load playlists"),
                                    spokenRetryLabel: String(localized: "Try loading playlists again"), retry: retry
                                )
                                .padding(20)
                            }
                        }
                        .revealSlot(0)
                        .transition(.opacity)
                    } else if hasNothingSaved, allPlaylists.isEmpty, !isLoading {
                        SavedPagePlaceholder(artworkSize: 48)
                            .padding(.horizontal, pageMargin)
                            .revealSlot(0)
                            .transition(.opacity)
                    } else if allPlaylists.isEmpty, !isLoading {
                        // In the middle of the page, as on Songs, Artists and Albums.
                        emptyState
                            .frame(maxWidth: .infinity, minHeight: max(0, height - 60))
                            .revealSlot(0)
                            .transition(.opacity)
                    }
                } placeholder: {
                    ShimmerSkeleton(
                        showsTitle: false, artworkSize: 48, rowVerticalPadding: 8, wideCount: 24, opensPages: true
                    )
                    .padding(.horizontal, pageMargin)
                    .accessibilityLabel("Loading playlists")
                }
            }
            // Pinning or unpinning from a playlist's menu moves the shelf and the list along smoothly.
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: pins.pins)
            .padding(.bottom, 20)
            .phoneLandscapeReadingWidth()
            .frame(maxWidth: .infinity)
        }
    }

    private func section(_ title: String, _ playlists: [PlaylistSummary]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle(title)
            playlistRows(playlists)
        }
    }

    /// Section titles get 28 pt above and 6 pt below on every Library page.
    private func sectionTitle(_ title: String) -> some View {
        SectionHeading(title: title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, pageMargin)
            .padding(.top, 28)
            .padding(.bottom, 6)
    }

    private func playlistRows(_ playlists: [PlaylistSummary]) -> some View {
        let slots = PlaceholderRevealTiming.standard.slots(for: allPlaylists.prefix(12).map(\.id))
        return OpeningRows {
            ForEach(playlists) { playlist in
                NavigationLink(value: AnyHashable(playlist)) {
                    PlaylistSummaryRow(summary: playlist, showsDivider: true)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight, isEnabled: usesTabletLayout)
                .accessibilityLabel("\(playlist.name), \(PlaylistFormatting.metadata(playlist))")
                .playlistContextMenu(playlist)
                .offlineDimmed(
                    onPhone.map { !$0.holds(playlistID: playlist.id) } ?? false, opening: AnyHashable(playlist)
                )
                .revealSlot(slots[playlist.id])
            }
        }
        .padding(.horizontal, pageMargin)
    }

    private var errorState: some View {
        PageLoadError(
            title: String(localized: "Couldn't load playlists"),
            spokenRetryLabel: String(localized: "Try loading playlists again"), retry: retry
        )
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No playlists yet", systemImage: "music.note.list")
        } actions: {
            if supportsEditing {
                Button(action: newPlaylist) {
                    Text("New Playlist…")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .tint(SongbirdColor.accent)
                .disabled(!canCreate)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
    }
}

private enum PlaylistSort: String, CaseIterable {
    case recentlyAdded = "Recently added"
    case name = "Name"

    var title: String {
        switch self {
        case .recentlyAdded: String(localized: "Recently added", comment: "Browse or filter label.")
        case .name: String(localized: "Name", comment: "Browse or filter label.")
        }
    }
}

#Preview("Library · Playlists") {
    NavigationStack {
        PlaylistsContent(
            allPlaylists: [
                PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 32, duration: 7_440),
                PlaylistSummary(id: "sunday-morning", name: "Sunday Morning", songCount: 18, duration: 4_260),
                PlaylistSummary(
                    id: "weekly", name: "Weekly Discoveries", songCount: 30, duration: 6_300, source: .feed),
                PlaylistSummary(
                    id: "friend", name: "A Friend's Road Trip", songCount: 41, duration: 9_120, source: .followed),
                PlaylistSummary(id: "workout", name: "Workout", songCount: 46, duration: 10_680),
            ],
            isLoading: false, hasError: false, canCreate: true,
            newPlaylist: {}, retry: {}
        )
        .navigationTitle("Playlists")
        .hiddenNavigationTitle()
    }
    .environment(PinnedPlaylists())
    .tint(SongbirdColor.accent)
}
