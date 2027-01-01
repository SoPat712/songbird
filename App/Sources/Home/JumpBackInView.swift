import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct JumpBackInDestination: Hashable, Sendable {
    let source: HomeSourceID
    var items: [JumpBackInItem]? = nil
}

struct JumpBackInView: View {
    let destination: JumpBackInDestination
    @Environment(AccountManager.self) private var accounts
    @State private var items: [JumpBackInItem]?
    @State private var hasError = false
    @State private var loadID = UUID()
    @State private var downloads = DownloadManager.shared
    @State private var clock = HomeClock()

    init(destination: JumpBackInDestination) {
        self.destination = destination
        _items = State(initialValue: destination.items)
    }

    var body: some View {
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        JumpBackInContent(items: items, clock: clock, hasError: hasError, retry: { await load() })
            .environment(
                \.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: accounts.currentAccountId) : nil
            )
            .keepsTime(clock)
            .task(id: JumpBackInLoad(source: currentSource, isOffline: isOffline)) { await load() }
            .refreshesItself {
                if isOffline { await OfflinePages.lookForServer(accounts: accounts, downloads: downloads) }
                await load()
            }
    }

    private var currentSource: HomeSourceID {
        HomeSourceID(
            accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
            capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities
        )
    }

    private func load() async {
        let source = currentSource
        guard source.accountID == destination.source.accountID, !Task.isCancelled else { return }
        // The load begun last is the one that shows: a new address starts another while the first still asks.
        let request = UUID()
        loadID = request
        hasError = false
        if items == nil {
            let cached = await ScreenResponseCache.load(
                [JumpBackInItem].self, accountID: source.accountID, key: "home.jump")
            guard loadID == request, source == currentSource, !Task.isCancelled else { return }
            items = cached
        }
        // Offline the page is what Home handed it or last saved; the server is asked nothing.
        guard !OfflinePages.isOffline(accounts: accounts, downloads: downloads) else {
            if items == nil { items = [] }
            return
        }
        guard accounts.musicFeatures.music.jumpBackIn, let connection = accounts.currentMusicConnection else {
            hasError = items == nil
            return
        }
        do {
            let library = connection.musicLibrary
            let history = connection.jellyfin.flatMap {
                AllstarrHistory(connection: $0, capabilities: accounts.currentCapabilities)
            }
            let plays = try? await history?.recentPlays().plays
            let service =
                plays?.contains(where: { $0.context?.kind == .mix }) == true
                ? connection.jellyfin.map {
                    AllstarrService(connection: $0, capabilities: accounts.currentCapabilities)
                } : nil
            let mixes = (try? await service?.mixes()) ?? []
            let loaded = try await library.homeJumpBackIn(history: plays, mixes: mixes)
            guard loadID == request, source == currentSource, !Task.isCancelled else { return }
            items = loaded
            hasError = false
            await ScreenResponseCache.save(loaded, accountID: source.accountID, key: "home.jump")
        } catch {
            guard loadID == request, source == currentSource, !Task.isCancelled else { return }
            hasError = items == nil
        }
    }
}

/// What the page loads for: its source, and whether the server may be asked.
private struct JumpBackInLoad: Hashable {
    let source: HomeSourceID
    let isOffline: Bool
}

private struct JumpBackInContent: View {
    let items: [JumpBackInItem]?
    let clock: HomeClock
    var hasError = false
    var retry: @MainActor () async -> Void = {}
    @AppStorage(CoverLayout.jumpBackInKey) private var chosenLayout = CoverLayout.medium
    /// What the page shows on this visit; nil is everything. It isn't remembered, or the page would look as if things
    /// were missing the next time.
    @State private var shownKind: JumpBackInKind?
    @State private var place = CoverPlace()
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var layout: CoverLayout {
        chosenLayout.drawn(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }
    private var kinds: [JumpBackInKind] { JumpBackInKind.kinds(in: items ?? []) }
    /// A kind whose last item left the page while it was chosen gives way to everything.
    private var kind: JumpBackInKind? { shownKind.flatMap { kinds.contains($0) ? $0 : nil } }
    private var shownItems: [JumpBackInItem]? {
        guard let kind else { return items }
        return items?.filter { $0.kind == kind }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                page(width: geometry.size.width - 2 * pageMargin)
                    .keepsCoverPlace(place, layout: layout, ids: { (shownItems ?? []).map(\.id) }, scroll: scroll)
            }
        }
        .phoneLandscapeReadingWidth()
        .background(Color(.systemBackground))
        .toolbar {
            if items?.isEmpty == false {
                ToolbarItem(placement: .topBarTrailing) { layoutMenu }
            }
        }
        .navigationTitle("Jump back in")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    private var layoutMenu: some View {
        CoverLayoutMenu(
            "View and what to show", layout: $chosenLayout, currentChoice: kind?.title ?? JumpBackInKind.everythingTitle
        ) {
            if kinds.count > 1 {
                CoverMenuChoices(
                    title: "Show", selection: Binding(get: { kind }, set: { shownKind = $0 }),
                    choices: [nil] + kinds.map(Optional.some),
                    name: { $0?.title ?? JumpBackInKind.everythingTitle })
            }
        }
    }

    private func page(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BrowseContentTitle(title: String(localized: "Jump back in"))
                    .padding(.horizontal, pageMargin)
                PlaceholderReveal(isPlaceholder: items == nil && !hasError, alignment: .leading) {
                    if let shownItems {
                        if shownItems.isEmpty {
                            ContentUnavailableView("Play something and it'll show up here", systemImage: "music.note")
                                .revealSlot(0)
                        } else {
                            grid(shownItems, width: width)
                        }
                    } else if hasError {
                        PageLoadError(
                            title: String(localized: "Couldn't load Jump back in"),
                            spokenRetryLabel: String(localized: "Try loading Jump back in again"), retry: retry
                        )
                        .revealSlot(0)
                    }
                } placeholder: {
                    grid(
                        Self.placeholderItems(
                            layout.placeholderCount(
                                width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)),
                        width: width
                    )
                    .redacted(reason: .placeholder)
                    .shimmering()
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading Jump back in")
                }
            }
        }
    }

    private func grid(_ items: [JumpBackInItem], width: CGFloat) -> some View {
        let slots = PlaceholderRevealTiming.standard.slots(for: items.prefix(12).map(\.id))
        return LazyVGrid(
            columns: layout.columns(width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize),
            alignment: .leading, spacing: layout.rowSpacing
        ) {
            ForEach(items) { item in
                HomeJumpBackInTile(item: item, clock: clock, layout: layout)
                    .offlineDimmed(onPhone.map { !$0.holds(item) } ?? false, opening: item.page)
                    .revealSlot(slots[item.id])
            }
        }
        .scrollTargetLayout()
        .animation(reduceMotion ? nil : SongbirdMotion.large, value: layout)
        .animation(reduceMotion ? nil : SongbirdMotion.list, value: kind)
        .padding(.horizontal, pageMargin)
        .padding(.vertical, 20)
    }

    private static func placeholderItems(_ count: Int) -> [JumpBackInItem] {
        (0..<count).map { index in
            .album(
                AlbumSummary(id: "loading-album-\(index)", title: "Album title", artist: "Artist name"),
                playedAt: .distantPast)
        }
    }
}

/// What Jump back in can be narrowed to.
enum JumpBackInKind: CaseIterable, Hashable {
    case album, playlist, artist

    /// The kinds on the page, in the menu's order.
    static func kinds(in items: [JumpBackInItem]) -> [JumpBackInKind] {
        let present = Set(items.map(\.kind))
        return allCases.filter(present.contains)
    }

    static var everythingTitle: String {
        String(localized: "Everything", comment: "Jump back in shows albums, playlists and artists.")
    }

    var title: String {
        switch self {
        case .album: String(localized: "Albums", comment: "Browse or filter label.")
        case .playlist: String(localized: "Playlists", comment: "Browse or filter label.")
        case .artist: String(localized: "Artists", comment: "Browse or filter label.")
        }
    }
}

extension JumpBackInItem {
    fileprivate var kind: JumpBackInKind {
        switch self {
        case .album: .album
        case .playlist: .playlist
        case .artist: .artist
        }
    }
}

private enum JumpBackInPreviewData {
    static let now = Date(timeIntervalSince1970: 1_793_635_200)
    static let items: [JumpBackInItem] =
        [
            .album(
                AlbumSummary(id: "halcyon-days", title: "Halcyon Days", artist: "Marlowe Kane"),
                playedAt: now.addingTimeInterval(-7_200)),
            .playlist(
                PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 32, duration: 7_200),
                playedAt: now.addingTimeInterval(-10_800)),
            .artist(
                ArtistSummary(id: "faint-machinery", name: "Faint Machinery"), playedAt: now.addingTimeInterval(-14_400)
            ),
        ]
        + (0..<12).map { index in
            .album(
                AlbumSummary(id: "album-\(index)", title: "Another favorite album", artist: "Artist name"),
                playedAt: now.addingTimeInterval(-Double(index + 1) * 86_400))
        }
}

#if DEBUG
/// `fixture-covers:jump`: Jump back in with its button and made-up items, without a server.
struct DebugJumpBackInScreen: View {
    var body: some View {
        NavigationStack {
            JumpBackInContent(items: JumpBackInPreviewData.items, clock: HomeClock(JumpBackInPreviewData.now))
        }
        .environment(\.locale, Locale(identifier: "en_US"))
    }
}
#endif

#Preview("Jump back in") {
    NavigationStack {
        JumpBackInContent(items: JumpBackInPreviewData.items, clock: HomeClock(JumpBackInPreviewData.now))
    }
}

#Preview("Jump back in · Loading") {
    NavigationStack {
        JumpBackInContent(items: nil, clock: HomeClock(JumpBackInPreviewData.now))
    }
}

#Preview("Jump back in · Accessibility") {
    NavigationStack {
        JumpBackInContent(items: JumpBackInPreviewData.items, clock: HomeClock(JumpBackInPreviewData.now))
    }
    .dynamicTypeSize(.accessibility5)
}

#Preview("Jump back in · iPad") {
    NavigationStack {
        JumpBackInContent(items: JumpBackInPreviewData.items, clock: HomeClock(JumpBackInPreviewData.now))
    }
    .measuresWidePage()
    .environment(\.usesTabletLayout, true)
    .frame(width: 870, height: 834)
}
