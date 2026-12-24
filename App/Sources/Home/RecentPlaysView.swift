import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct RecentPlaysDestination: Hashable, Sendable {
    let source: HomeSourceID
    /// What Home shows, for when nothing else was kept.
    var plays: [RecentPlay] = []
}

/// Everything the listener has played, by day, with the time of each play.
struct RecentPlaysView: View {
    let destination: RecentPlaysDestination
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var itemFacts: ItemFactsStore?
    @State private var model = RecentPlaysModel()
    @State private var downloads = DownloadManager.shared

    private static let cacheKey = "recent.plays"

    var body: some View {
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        TimelineView(.everyMinute) { context in
            // Read again with every minute, so an open page follows the listener into another time zone. The calendar in
            // the environment always equals itself, and nothing here would learn that its zone has changed.
            let calendar = Calendar.current
            RecentPlaysContent(
                days: model.plays.map { RecentPlaysModel.days($0, calendar: calendar) }, calendar: calendar,
                now: context.date, hasError: model.hasError, hasMore: model.next != nil && !isOffline,
                moreFailed: model.moreFailed, answers: model.answers, play: { player.play([$0.track]) },
                retry: { await load() },
                loadMore: { await model.loadMore(read) })
        }
        .environment(
            \.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: accounts.currentAccountId) : nil
        )
        .task(id: RecentPlaysLoad(source: currentSource, isOffline: isOffline)) { await load() }
        .refreshesItself {
            if isOffline { await OfflinePages.lookForServer(accounts: accounts, downloads: downloads) }
            await load()
        }
        .onChange(of: model.plays) { itemFacts?.prefetch(model.songIDs) }
    }

    private var currentSource: HomeSourceID {
        HomeSourceID(
            accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
            capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities
        )
    }

    private func load() async {
        let accountID = accounts.currentAccountId
        guard accountID == destination.source.accountID else { return }
        if model.plays == nil,
            let kept = await ScreenResponseCache.load([RecentPlay].self, accountID: accountID, key: Self.cacheKey)
        {
            model.show(kept: kept)
        }
        guard accountID == accounts.currentAccountId, !Task.isCancelled else { return }
        // Offline the page is what was kept, or what Home handed it; the server is asked nothing.
        guard !OfflinePages.isOffline(accounts: accounts, downloads: downloads) else {
            model.show(kept: destination.plays)
            return
        }
        await model.load(read)
        guard accountID == accounts.currentAccountId, !model.firstPage.isEmpty else { return }
        await ScreenResponseCache.save(model.firstPage, accountID: accountID, key: Self.cacheKey)
    }

    private func read(_ cursor: RecentPlaysCursor?) async throws -> RecentPlaysPage {
        guard let connection = accounts.currentMusicConnection else { throw URLError(.notConnectedToInternet) }
        let history = connection.jellyfin.flatMap {
            AllstarrHistory(connection: $0, capabilities: accounts.currentCapabilities)
        }
        return try await connection.musicLibrary.recentPlaysPage(history: history, after: cursor)
    }
}

/// What the page loads for: its source, and whether the server may be asked.
private struct RecentPlaysLoad: Hashable {
    let source: HomeSourceID
    let isOffline: Bool
}

private struct RecentPlaysContent: View {
    let days: [RecentPlaysDay]?
    /// The one `days` were made with.
    var calendar = Calendar.current
    let now: Date
    var hasError = false
    var hasMore = false
    var moreFailed = false
    var answers = 0
    var showsSongContextMenus = true
    var play: @MainActor (LibraryTrack) -> Void = { _ in }
    var retry: @MainActor () async -> Void = {}
    var loadMore: @MainActor () async -> Void = {}
    @Environment(\.locale) private var locale
    @Environment(\.usesTabletLayout) private var usesTabletLayout

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BrowseContentTitle(title: String(localized: "Recently played"))
                    .padding(.horizontal, SongbirdSpacing.page)
                PlaceholderReveal(isPlaceholder: days == nil && !hasError, alignment: .leading) {
                    if let days {
                        if days.isEmpty {
                            ContentUnavailableView("Play something and it'll show up here", systemImage: "music.note")
                                .revealSlot(0)
                        } else {
                            list(days)
                        }
                    } else if hasError {
                        PageLoadError(
                            title: String(localized: "Couldn't load Recently played"),
                            spokenRetryLabel: String(localized: "Try loading Recently played again"), retry: retry
                        )
                        .revealSlot(0)
                    }
                } placeholder: {
                    list(Self.placeholderDays)
                        .redacted(reason: .placeholder)
                        .shimmering()
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Loading Recently played")
                }
            }
            .frame(maxWidth: usesTabletLayout ? 900 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .phoneLandscapeReadingWidth()
        .background(Color(.systemBackground))
        .navigationTitle("Recently played")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    private func list(_ days: [RecentPlaysDay]) -> some View {
        // Only the first rows rise in one after another; the rest are below the screen.
        let first = days.lazy.flatMap(\.plays).prefix(10).map(\.id)
        let slots = Dictionary(first.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { first, _ in first })
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(days) { day in
                Section {
                    ForEach(day.plays) { entry in
                        HomeRecentSongRow(
                            recent: entry.play, now: now, play: { play(entry.play.song) },
                            showsSongContextMenus: showsSongContextMenus,
                            timeOfDay: RecentPlaysFormatting.time(
                                entry.play.playedAt, locale: locale, calendar: calendar)
                        )
                        .revealSlot(slots[entry.id] ?? slots.count)
                    }
                } header: {
                    SectionHeading(
                        title: RecentPlaysFormatting.title(
                            day.date, now: now, locale: locale, calendar: calendar),
                        size: .detail
                    )
                    .padding(.top, day.id == days.first?.id ? 14 : 26)
                    .padding(.bottom, 4)
                    .revealSlot(day.plays.first.flatMap { slots[$0.id] }.map { $0 - 1 } ?? slots.count)
                }
            }
            if hasMore { more }
        }
        .padding(.leading, SongbirdSpacing.page)
        .padding(.bottom, 20)
    }

    private var more: some View {
        Group {
            if moreFailed {
                TryAgainButton(spokenLabel: String(localized: "Try loading older plays again"), retry: loadMore)
            } else {
                LoadingDots()
                    .accessibilityLabel("Loading older plays")
                    // Asked again after each answer, as the end can still be on screen.
                    .task(id: answers) { await loadMore() }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .padding(.trailing, SongbirdSpacing.page)
    }

    private static let placeholderDays = [
        RecentPlaysDay(
            date: .distantPast,
            plays: (0..<9).map { index in
                RecentPlaysEntry(
                    play: RecentPlay(
                        song: LibraryTrack(
                            track: PlayableTrack(
                                id: "loading-\(index)", title: "A song's title", artist: "Artist name", duration: 200)),
                        playedAt: .distantPast))
            })
    ]
}

#if DEBUG
/// The page without a server, for previews and `fixture-recently-played`.
struct DebugRecentPlaysScreen: View {
    private static let now = Date(timeIntervalSince1970: 1_793_635_200)
    private static let songs = [
        ("Two Moons Over Ohio", "Juno Reyes & Ada Mirren"), ("Northern Lights", "Halcyon"),
        ("Paper Moons", "Marlowe Kane"), ("Ember Season", "The Tidelines"), ("Cartographer", "Static Bloom"),
    ]

    var body: some View {
        RecentPlaysContent(
            days: RecentPlaysModel.days(
                (0..<24).map { index in
                    let song = Self.songs[index % Self.songs.count]
                    return RecentPlay(
                        song: LibraryTrack(
                            track: PlayableTrack(id: "song-\(index % 5)", title: song.0, artist: song.1, duration: 214)),
                        playedAt: Self.now.addingTimeInterval(-Double(index * index) * 1_500))
                }, calendar: .current),
            now: Self.now, showsSongContextMenus: false)
    }
}

#Preview("Recently played") {
    NavigationStack { DebugRecentPlaysScreen() }
}

#Preview("Recently played · Loading") {
    NavigationStack { RecentPlaysContent(days: nil, now: .now) }
}

#Preview("Recently played · Accessibility") {
    NavigationStack { DebugRecentPlaysScreen() }
        .dynamicTypeSize(.accessibility3)
}
#endif
