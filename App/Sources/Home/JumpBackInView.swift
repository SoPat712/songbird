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

    init(destination: JumpBackInDestination) {
        self.destination = destination
        _items = State(initialValue: destination.items)
    }

    var body: some View {
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        TimelineView(.periodic(from: .now, by: 60)) { context in
            JumpBackInContent(items: items, now: context.date, hasError: hasError, retry: { await load() })
                .environment(
                    \.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: accounts.currentAccountId) : nil)
        }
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
    let now: Date
    var hasError = false
    var retry: @MainActor () async -> Void = {}
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.usesWideContent) private var usesWideContent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BrowseContentTitle(title: String(localized: "Jump back in"))
                    .padding(.horizontal, SongbirdSpacing.page)
                PlaceholderReveal(isPlaceholder: items == nil && !hasError, alignment: .leading) {
                    if let items {
                        if items.isEmpty {
                            ContentUnavailableView("Play something and it'll show up here", systemImage: "music.note")
                                .revealSlot(0)
                        } else {
                            grid(items)
                        }
                    } else if hasError {
                        PageLoadError(
                            title: String(localized: "Couldn't load Jump back in"),
                            spokenRetryLabel: String(localized: "Try loading Jump back in again"), retry: retry
                        )
                        .revealSlot(0)
                    }
                } placeholder: {
                    grid(Self.placeholderItems)
                        .redacted(reason: .placeholder)
                        .shimmering()
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Loading Jump back in")
                }
            }
        }
        .phoneLandscapeReadingWidth()
        .background(Color(.systemBackground))
        .navigationTitle("Jump back in")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    private func grid(_ items: [JumpBackInItem]) -> some View {
        let slots = PlaceholderRevealTiming.standard.slots(for: items.prefix(12).map(\.id))
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
            ForEach(items) { item in
                HomeJumpBackInTile(item: item, now: now, showsLargeCover: true)
                    .offlineDimmed(onPhone.map { !$0.holds(item) } ?? false, opening: item.page)
                    .revealSlot(slots[item.id])
            }
        }
        .padding(.horizontal, SongbirdSpacing.page)
        .padding(.vertical, 20)
    }

    /// Three covers across a phone, two at the largest text sizes, and as many as fit a wide screen.
    private var columns: [GridItem] {
        let minimum: CGFloat =
            dynamicTypeSize.isAccessibilitySize ? 150 : usesWideContent || usesTabletLayout ? 140 : 104
        return [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .top)]
    }

    private static let placeholderItems: [JumpBackInItem] = (0..<6).map { index in
        .album(
            AlbumSummary(id: "loading-album-\(index)", title: "Album title", artist: "Artist name"),
            playedAt: .distantPast)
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
            .artist(ArtistSummary(id: "static-bloom", name: "Static Bloom"), playedAt: now.addingTimeInterval(-14_400)),
        ]
        + (0..<12).map { index in
            .album(
                AlbumSummary(id: "album-\(index)", title: "Another favorite album", artist: "Artist name"),
                playedAt: now.addingTimeInterval(-Double(index + 1) * 86_400))
        }
}

#Preview("Jump back in") {
    NavigationStack {
        JumpBackInContent(items: JumpBackInPreviewData.items, now: JumpBackInPreviewData.now)
    }
}

#Preview("Jump back in · Loading") {
    NavigationStack {
        JumpBackInContent(items: nil, now: JumpBackInPreviewData.now)
    }
}

#Preview("Jump back in · Accessibility") {
    NavigationStack {
        JumpBackInContent(items: JumpBackInPreviewData.items, now: JumpBackInPreviewData.now)
    }
    .dynamicTypeSize(.accessibility5)
}

#Preview("Jump back in · iPad") {
    NavigationStack {
        JumpBackInContent(items: JumpBackInPreviewData.items, now: JumpBackInPreviewData.now)
    }
    .environment(\.usesTabletLayout, true)
    .frame(width: 870, height: 834)
}
