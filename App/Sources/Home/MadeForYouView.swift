import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Every Made for you mix as one list, in the Playlists page's shape. Home's row of large cards "is very long" to
/// swipe through.
struct MadeForYouDestination: Hashable, Sendable {
    let source: HomeSourceID
    /// allstarr's mixes, each loaded when it is opened.
    var storedMixes: [HomeStoredMix] = []
    /// The app's own mixes on plain Jellyfin, which Home already holds whole.
    var mixes: [Mix] = []
    /// The section's own name where the list isn't Made for you (For You's daily mixes and service feeds).
    var title: String? = nil
}

struct MadeForYouView: View {
    let destination: MadeForYouDestination
    @Environment(AccountManager.self) private var accounts
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @State private var loadingMixID: String?
    @State private var openTask: Task<Void, Never>?
    @State private var showsError = false
    /// Offline, the songs saved for each of allstarr's mixes, by the mix's id.
    @State private var savedMixSongs: [String: [String]] = [:]

    var body: some View {
        let isOffline = OfflinePages.isOffline(accounts: accounts)
        MadeForYouContent(
            storedMixes: destination.storedMixes, mixes: destination.mixes, loadingMixID: loadingMixID, open: open,
            title: destination.title ?? String(localized: "Made for you"),
            savedMixSongs: isOffline ? savedMixSongs : [:]
        )
        .environment(
            \.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: destination.source.accountID) : nil
        )
        .task(id: isOffline) {
            guard isOffline else { return }
            var songs: [String: [String]] = [:]
            for mix in destination.storedMixes where mix.isReady {
                if let saved = await SavedMixes.mix(mix.id, accountID: destination.source.accountID) {
                    songs[mix.id] = saved.tracks.map(\.id)
                }
            }
            guard !Task.isCancelled else { return }
            savedMixSongs = songs
        }
        .alert("Couldn't load this mix", isPresented: $showsError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection and try again.")
        }
        .onDisappear { openTask?.cancel() }
    }

    private var currentSource: HomeSourceID {
        HomeSourceID(
            accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
            capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities
        )
    }

    /// Loads the mix's songs as Home does, from the saved copy when there is one, and opens its page.
    private func open(_ mix: HomeStoredMix) {
        let source = currentSource
        guard mix.isReady, loadingMixID == nil, source.accountID == destination.source.accountID else { return }
        loadingMixID = mix.id
        openTask = Task {
            defer { loadingMixID = nil }
            do {
                var result = await SavedMixes.cached(mix.id, accountID: source.accountID)
                if result == nil, OfflinePages.isOffline(accounts: accounts) {
                    result = await SavedMixes.offline(
                        mix.summary, coverURLs: mix.coverURLs, accountID: source.accountID)
                }
                if result == nil {
                    guard let connection = accounts.currentConnection else { throw URLError(.notConnectedToInternet) }
                    let service = AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
                    let tracks = try SavedMixes.songs(await service.mixItems(mixId: mix.id), of: mix.summary)
                    try Task.checkCancellation()
                    let loaded = Mix(
                        id: mix.id, title: mix.summary.name, reason: mix.summary.description,
                        tracks: tracks, coverURLs: mix.coverURLs
                    )
                    await SavedMixes.keep(loaded, accountID: source.accountID)
                    result = loaded
                }
                guard let result, source.accountID == accounts.currentAccountId, !Task.isCancelled else { return }
                router?.show(result)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                showsError = true
            }
        }
    }
}

struct MadeForYouContent: View {
    let storedMixes: [HomeStoredMix]
    let mixes: [Mix]
    var loadingMixID: String?
    var open: @MainActor (HomeStoredMix) -> Void = { _ in }
    var title = String(localized: "Made for you")
    /// Offline, the songs saved for each of allstarr's mixes, by the mix's id.
    var savedMixSongs: [String: [String]] = [:]
    @AppStorage(CoverLayout.mixesKey) private var chosenLayout = CoverLayout.list
    @State private var place = CoverPlace()
    @Environment(\.locale) private var locale
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.readingContentWidth) private var readingContentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onPhoneIndex) private var onPhone

    private var layout: CoverLayout {
        chosenLayout.drawn(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }
    private var ids: [String] { storedMixes.map(\.id) + mixes.map(\.id) }
    private var count: Int { storedMixes.count + mixes.count }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                page(width: min(geometry.size.width, readingContentWidth) - 2 * pageMargin)
                    .keepsCoverPlace(place, layout: layout, ids: { ids }, scroll: scroll)
            }
        }
        .background(Color(.systemBackground))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                CoverLayoutMenu("View", layout: $chosenLayout)
            }
        }
        .navigationTitle(title)
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    private func page(width: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                LibraryPageHeader(
                    title: title, count: count,
                    spokenCount: String(AttributedString(localized: "^[\(count) mix](inflect: true)").characters)
                )
                PlaceholderReveal(isPlaceholder: false, spacing: 0) {
                    grid(width: width)
                        .padding(.horizontal, pageMargin)
                } placeholder: {
                    EmptyView()
                }
            }
            .padding(.bottom, 20)
            .phoneLandscapeReadingWidth()
            .frame(maxWidth: .infinity)
        }
    }

    private func grid(width: CGFloat) -> some View {
        let slots = PlaceholderRevealTiming.standard.slots(for: ids.prefix(12))
        return CoverGrid(layout: layout, width: width) {
            ForEach(storedMixes) { mix in
                Button {
                    open(mix)
                } label: {
                    MadeForYouTile(
                        title: mix.summary.name, subtitle: subtitle(mix), shortSubtitle: shortSubtitle(mix),
                        layout: layout, isLoading: loadingMixID == mix.id, opens: mix.isReady
                    ) {
                        MixArtwork(summary: mix.summary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(!mix.isReady || loadingMixID != nil)
                .hoverEffect(layout == .list ? .highlight : .lift, isEnabled: usesTabletLayout)
                .accessibilityLabel("\(mix.summary.name), \(subtitle(mix))")
                .accessibilityHint(mix.isReady ? String(localized: "Open mix") : "")
                .offlineDimmed(isUnavailable(mix)) { open(mix) }
                .revealSlot(slots[mix.id])
            }
            ForEach(mixes) { mix in
                NavigationLink(value: AnyHashable(mix)) {
                    MadeForYouTile(
                        title: mix.title, subtitle: HomeFormatting.mixMetadata(mix, locale: locale),
                        shortSubtitle: HomeFormatting.songCount(mix.tracks.count, locale: locale), layout: layout
                    ) {
                        PlaylistMosaic(urls: covers(mix))
                    }
                }
                .buttonStyle(.plain)
                .hoverEffect(layout == .list ? .highlight : .lift, isEnabled: usesTabletLayout)
                .accessibilityLabel("\(mix.title), \(HomeFormatting.mixMetadata(mix, locale: locale))")
                .accessibilityHint("Open mix")
                .offlineDimmed(onPhone.map { !$0.holds(mix: mix) } ?? false, opening: AnyHashable(mix))
                .revealSlot(slots[mix.id])
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.large, value: layout)
    }

    /// Offline, a mix is in full color when its playlist was downloaded, or when one of the songs saved for it is
    /// on the phone.
    private func isUnavailable(_ mix: HomeStoredMix) -> Bool {
        guard let onPhone, mix.isReady else { return false }
        return !onPhone.holds(playlistID: mix.summary.playlistId) && !onPhone.holds(anyOf: savedMixSongs[mix.id] ?? [])
    }

    /// What Home's card says under the name: the mix's size, or why it can't be opened yet.
    private func subtitle(_ mix: HomeStoredMix) -> String {
        if let reason = mix.unavailableReason { return reason }
        let size =
            "\(HomeFormatting.songCount(mix.summary.itemCount, locale: locale)) · \(HomeFormatting.duration(mix.summary.duration, locale: locale))"
        return loadingMixID == mix.id ? String(localized: "Loading…") : size
    }

    /// The size without the length; why a mix can't be opened, or that it loads, stays whole.
    private func shortSubtitle(_ mix: HomeStoredMix) -> String {
        guard mix.isReady, loadingMixID != mix.id else { return subtitle(mix) }
        return HomeFormatting.songCount(mix.summary.itemCount, locale: locale)
    }

    private func covers(_ mix: Mix) -> [URL] {
        // Songs' artwork first, as on Home's card; a mix-level cover only when no song has art.
        let songCovers = mix.tracks.compactMap(\.artworkURL)
        var seen: Set<URL> = []
        return Array((songCovers.isEmpty ? mix.coverURLs : songCovers).filter { seen.insert($0).inserted }.prefix(4))
    }
}

/// A mix as a cover, or in the Playlists page's row: a 48 pt cover, the name, a line of detail and a chevron, with the
/// divider starting at the name. The row is one of its own and not the cover's (`CoverTile`), which always ends in the
/// chevron.
private struct MadeForYouTile<Cover: View>: View {
    let title: String
    let subtitle: String
    let shortSubtitle: String
    let layout: CoverLayout
    let isLoading: Bool
    /// A mix that isn't built yet has nothing to open, so its row shows no chevron.
    let opens: Bool
    let cover: Cover

    init(
        title: String, subtitle: String, shortSubtitle: String, layout: CoverLayout, isLoading: Bool = false,
        opens: Bool = true, @ViewBuilder cover: () -> Cover
    ) {
        self.title = title
        self.subtitle = subtitle
        self.shortSubtitle = shortSubtitle
        self.layout = layout
        self.isLoading = isLoading
        self.opens = opens
        self.cover = cover()
    }

    var body: some View {
        // Stacked, so that the row and the cover are in one place while one fades into the other.
        ZStack(alignment: .topLeading) {
            if layout == .list {
                OpeningRowLabel(
                    title: title, subtitle: subtitle, showsDivider: true, picture: { cover },
                    trailing: {
                        if isLoading {
                            LoadingDots(size: .small)
                                .accessibilityHidden(true)
                        } else if opens {
                            RowChevron()
                        }
                    }
                )
            } else {
                // Three across has room for the length beside a small count only, and a page with it under half of its
                // covers looks uneven.
                CoverTile(
                    title: title, subtitle: layout == .medium ? shortSubtitle : subtitle,
                    shortSubtitle: shortSubtitle, layout: layout
                ) { corner in
                    cover
                        .coverLoading(isLoading)
                        .clipShape(.rect(cornerRadius: corner))
                }
            }
        }
    }
}

extension View {
    /// Covers the picture of something that is being opened with the dots, as on Home's and For You's cards.
    func coverLoading(_ isLoading: Bool) -> some View {
        modifier(CoverLoading(isLoading: isLoading))
    }
}

private struct CoverLoading: ViewModifier {
    let isLoading: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if isLoading {
                    ZStack {
                        Color(.secondarySystemBackground)
                        LoadingDots(size: .small)
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoading)
    }
}

#Preview("Made for you · See all") {
    NavigationStack {
        MadeForYouContent(
            storedMixes: [],
            mixes: (1...8).map { index in
                Mix(
                    id: "mix-\(index)", title: "Mix \(index)", reason: "Because you played it", tracks: [],
                    coverURLs: [])
            }
        )
    }
}
