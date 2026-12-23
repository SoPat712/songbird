import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

struct HomeSections: View {
    let feed: HomeFeed
    let now: Date
    let playMix: @MainActor (Mix) -> Void
    let playSong: @MainActor (LibraryTrack) -> Void
    var showsSongContextMenus = true
    var storedMixes: [HomeStoredMix]?
    var releases: [AllstarrRelease] = []
    var followedArtistCount = 0
    var loadingMixID: String?
    var openStoredMix: @MainActor (HomeStoredMix) -> Void = { _ in }
    var playStoredMix: @MainActor (HomeStoredMix) -> Void = { _ in }
    var openReleases: @MainActor () -> Void = {}
    var loadingSections: Set<HomeLoadingSection> = []
    /// Offline, the sections nothing was saved for: each keeps its place, drawn empty and still.
    var emptySections: Set<HomeLoadingSection> = []
    /// Offline, each opened Made for you mix's songs, by the mix's id.
    var savedMixSongs: [String: [String]] = [:]
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.usesWideContent) private var usesWideContent
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsAllRecentPlays = false
    @State private var availableWidth: CGFloat = 390

    private var usesGrid: Bool { usesWideContent }
    private var mixColumnCount: Int {
        let minimumWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 340 : 240
        return max(1, Int((max(0, availableWidth - 2 * SongbirdSpacing.page) + 16) / (minimumWidth + 16)))
    }
    private var mixWidth: CGFloat {
        let maximumWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 400 : 300
        return min(
            maximumWidth,
            max(
                0,
                (availableWidth - 2 * SongbirdSpacing.page - CGFloat(mixColumnCount - 1) * 16) / CGFloat(mixColumnCount)
            ))
    }
    private var mixColumns: [GridItem] {
        Array(repeating: GridItem(.fixed(mixWidth), spacing: 16, alignment: .top), count: mixColumnCount)
    }

    var body: some View {
        let _ = DebugBodyCount.tick("HomeSections")
        VStack(alignment: .leading, spacing: usesGrid ? 22 : 24) {
            ForEach([HomeLoadingSection.mixes, .recentlyPlayed, .releases, .jumpBackIn, .albums], id: \.self) {
                section in
                sectionContent(section)
                    .id(section)
            }
        }
        .scrollTargetLayout()
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: loadingSections)
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.width
        } action: { width in
            availableWidth = width
        }
        #if DEBUG
        // The `home-made-for-you` route opens the Made for you list once the mixes are in, for a screenshot. On an
        // allstarr account that keeps mixes (or hasn't said yet) it waits for the server's list: before the
        // server's capabilities arrive Home shows the app's own mixes, and the list opened then pictured those.
        .task(id: "\(storedMixes?.count ?? -1) \(feed.madeForYou.count) \(accounts?.currentCapabilities != nil)") {
            let capabilities = accounts?.currentCapabilities
            let serverKeepsMixes =
                accounts?.currentMusicConnection?.isAllstarr == true
                && (capabilities == nil || capabilities?.supports(.mixes) == true)
            guard UITestSupport.route?.name == "home-made-for-you", !UITestRouteSession.shared.isFinished,
                !(serverKeepsMixes && storedMixes == nil),
                (storedMixes?.count ?? feed.madeForYou.count) > 0
            else { return }
            openMadeForYou()
            UITestRouteSession.shared.loaded("home-made-for-you")
        }
        // `home-jump-back-in` opens Jump back in's own page the same way.
        .task(id: feed.jumpBackIn.count) {
            guard UITestSupport.route?.name == "home-jump-back-in", !UITestRouteSession.shared.isFinished,
                !feed.jumpBackIn.isEmpty, let accounts, let router
            else { return }
            router.show(
                JumpBackInDestination(
                    source: HomeSourceID(
                        accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
                        capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities
                    ),
                    items: feed.jumpBackIn
                ))
            UITestRouteSession.shared.loaded("home-jump-back-in")
        }
        #endif
    }

    @ViewBuilder
    private func sectionContent(_ section: HomeLoadingSection) -> some View {
        let isLoading = loadingSections.contains(section)
        if emptySections.contains(section), !isLoading, !hasContent(section) {
            HomeSkeleton(now: now, section: section, isStill: true)
                .transition(.opacity)
        } else if isLoading || hasContent(section) {
            PlaceholderReveal(isPlaceholder: isLoading, alignment: .leading) {
                if !isLoading { loadedContent(section) }
            } placeholder: {
                HomeSkeleton(now: now, section: section)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func loadedContent(_ section: HomeLoadingSection) -> some View {
        switch section {
        case .mixes:
            if let storedMixes {
                if !storedMixes.isEmpty { storedMadeForYou(storedMixes).transition(.opacity) }
            } else if !feed.madeForYou.isEmpty {
                madeForYou.transition(.opacity)
            }
        case .recentlyPlayed:
            if !feed.recentlyPlayed.isEmpty { recentlyPlayed.transition(.opacity) }
        case .releases:
            if !releases.isEmpty {
                HomeReleasesSection(releases: releases, followedArtistCount: followedArtistCount, open: openReleases)
                    // New releases are the services' and seldom on the phone; their list opens from its saved copy.
                    .offlineDimmed(onPhone != nil) { openReleases() }
                    .revealSlot(Self.firstSlot(.releases))
                    .transition(.opacity)
            }
        case .jumpBackIn:
            if !feed.jumpBackIn.isEmpty { jumpBackIn.transition(.opacity) }
        case .albums:
            VStack(alignment: .leading, spacing: usesGrid ? 22 : 24) {
                albumRow(String(localized: "Recently added"), albums: feed.albums.recentlyAdded, slot: 0)
                albumRow(String(localized: "Most played"), albums: feed.albums.mostPlayed, slot: 4)
            }
            .transition(.opacity)
        }
    }

    private func hasContent(_ section: HomeLoadingSection) -> Bool {
        switch section {
        case .mixes: storedMixes.map { !$0.isEmpty } ?? !feed.madeForYou.isEmpty
        case .recentlyPlayed: !feed.recentlyPlayed.isEmpty
        case .releases: !releases.isEmpty
        case .jumpBackIn: !feed.jumpBackIn.isEmpty
        case .albums: !feed.albums.isEmpty
        }
    }

    /// Each section's first reveal slot, so a Home that arrives all at once rises top to bottom.
    static func firstSlot(_ section: HomeLoadingSection) -> Int {
        switch section {
        case .mixes: 0
        case .recentlyPlayed: 2
        case .releases: 7
        case .jumpBackIn: 8
        case .albums: 15
        }
    }

    /// allstarr's mixes Home shows: the first few of the day's order. For You lists every one, and the heading
    /// opens them all here too.
    static let storedMixLimit = 4

    private func storedMadeForYou(_ allMixes: [HomeStoredMix]) -> some View {
        let mixes = Array(allMixes.prefix(Self.storedMixLimit))
        return VStack(alignment: .leading, spacing: 12) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        storedMixHeading(allMixes)
                        if !usesGrid { AllstarrBrandChip() }
                    }
                    .padding(.horizontal, SongbirdSpacing.page)
                } else {
                    HStack(alignment: .center) {
                        storedMixHeading(allMixes)
                        Spacer(minLength: 8)
                        if !usesGrid { AllstarrBrandChip() }
                    }
                    .padding(.horizontal, SongbirdSpacing.page)
                }
            }
            .revealSlot(Self.firstSlot(.mixes))
            if usesGrid {
                LazyVGrid(columns: mixColumns, alignment: .leading, spacing: 16) {
                    ForEach(Array(mixes.enumerated()), id: \.element.id) { index, mix in
                        HomeStoredMixCard(
                            mix: mix,
                            width: mixWidth,
                            isGridTile: true,
                            isLoading: loadingMixID == mix.id,
                            open: { openStoredMix(mix) },
                            play: { playStoredMix(mix) }
                        )
                        .offlineDimmed(isUnavailable(mix)) { openStoredMix(mix) }
                        .revealSlot(Self.firstSlot(.mixes) + 1 + index)
                    }
                }
                .padding(.horizontal, SongbirdSpacing.page)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(Array(mixes.enumerated()), id: \.element.id) { index, mix in
                            HomeStoredMixCard(
                                mix: mix,
                                width: dynamicTypeSize.isAccessibilitySize
                                    ? max(340, availableWidth - 2 * SongbirdSpacing.page) : 300,
                                isLoading: loadingMixID == mix.id,
                                open: { openStoredMix(mix) },
                                play: { playStoredMix(mix) }
                            )
                            .offlineDimmed(isUnavailable(mix)) { openStoredMix(mix) }
                            .revealSlot(Self.firstSlot(.mixes) + 1 + index)
                        }
                    }
                    .padding(.horizontal, SongbirdSpacing.page)
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                // Bound taps while letting artwork shadows draw outside the scroll view.
                .contentShape(.rect)
            }
        }
    }

    /// Offline, a Made for you mix is in full color when its playlist was downloaded, or when it was opened before
    /// and one of the songs it held is on the phone.
    private func isUnavailable(_ mix: HomeStoredMix) -> Bool {
        guard let onPhone else { return false }
        return !onPhone.holds(playlistID: mix.summary.playlistId) && !onPhone.holds(anyOf: savedMixSongs[mix.id] ?? [])
    }

    /// The title and when the mixes were refreshed share one line where they fit, and stack where they don't (large
    /// text): two lines took room above the cards for one short fact.
    private func storedMixHeading(_ mixes: [HomeStoredMix]) -> some View {
        let title = madeForYouTitle(opensList: mixes.count > 2, showsMore: mixes.count > Self.storedMixLimit)
        let updatedAt = mixes.compactMap(\.summary.updatedAt).max()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title
                if let updatedAt { refreshed(updatedAt, compact: true).lineLimit(1) }
            }
            VStack(alignment: .leading, spacing: 0) {
                title
                if let updatedAt { refreshed(updatedAt, compact: false).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private func refreshed(_ date: Date, compact: Bool) -> some View {
        Text(
            "Refreshed \(HomeFormatting.relativeTime(date, now: now, compact: compact, locale: locale, calendar: calendar, timeZone: timeZone))"
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    /// The title opens the whole list where the cards are a long row to swipe through, in the same
    /// way as Jump back in's, or where Home shows only some of them. A grid otherwise shows every mix.
    private func madeForYouTitle(opensList: Bool, showsMore: Bool = false) -> some View {
        var opens: (@MainActor () -> Void)?
        if opensList, !usesGrid || showsMore { opens = { openMadeForYou() } }
        return SectionHeading(title: String(localized: "Made for you"), opens: opens)
    }

    private func openMadeForYou() {
        guard let accounts, let router else { return }
        router.show(
            MadeForYouDestination(
                source: HomeSourceID(
                    accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
                    capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities
                ),
                storedMixes: storedMixes ?? [], mixes: storedMixes == nil ? feed.madeForYou : []
            ))
    }

    private var madeForYou: some View {
        VStack(alignment: .leading, spacing: 12) {
            madeForYouTitle(opensList: feed.madeForYou.count > 2)
                .padding(.horizontal, SongbirdSpacing.page)
                .revealSlot(Self.firstSlot(.mixes))
            if usesGrid {
                LazyVGrid(columns: mixColumns, alignment: .leading, spacing: 16) {
                    ForEach(Array(feed.madeForYou.enumerated()), id: \.element.id) { index, mix in
                        HomeMixCard(mix: mix, width: mixWidth, isGridTile: true, play: { playMix(mix) })
                            .offlineDimmed(onPhone.map { !$0.holds(mix: mix) } ?? false, opening: AnyHashable(mix))
                            .revealSlot(Self.firstSlot(.mixes) + 1 + index)
                    }
                }
                .padding(.horizontal, SongbirdSpacing.page)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(feed.madeForYou.enumerated()), id: \.element.id) { index, mix in
                            HomeMixCard(
                                mix: mix,
                                width: dynamicTypeSize.isAccessibilitySize
                                    ? max(340, availableWidth - 2 * SongbirdSpacing.page) : 300,
                                play: { playMix(mix) }
                            )
                            .offlineDimmed(onPhone.map { !$0.holds(mix: mix) } ?? false, opening: AnyHashable(mix))
                            .revealSlot(Self.firstSlot(.mixes) + 1 + index)
                        }
                    }
                    .padding(.horizontal, SongbirdSpacing.page)
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                // Bound taps while letting artwork shadows draw outside the scroll view.
                .contentShape(.rect)
            }
        }
    }

    private var jumpBackIn: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(
                title: String(localized: "Jump back in"),
                opens: {
                    guard let accounts, let router else { return }
                    router.show(
                        JumpBackInDestination(
                            source: HomeSourceID(
                                accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
                                capabilities: accounts.currentCapabilities,
                                musicCapabilities: accounts.currentMusicCapabilities
                            ),
                            items: feed.jumpBackIn
                        ))
                },
                showsArrow: !usesGrid
            )
            .revealSlot(Self.firstSlot(.jumpBackIn))
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: usesGrid ? 10 : 8), count: jumpColumnCount),
                spacing: usesGrid ? 10 : 8
            ) {
                ForEach(Array(feed.jumpBackIn.prefix(6).enumerated()), id: \.element.id) { index, item in
                    HomeJumpBackInTile(item: item, now: now)
                        .offlineDimmed(onPhone.map { !$0.holds(item) } ?? false, opening: item.page)
                        .revealSlot(Self.firstSlot(.jumpBackIn) + 1 + index)
                }
            }
        }
        .padding(.horizontal, SongbirdSpacing.page)
    }

    @ViewBuilder
    private func albumRow(_ title: String, albums: [AlbumSummary], slot: Int) -> some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle(title)
                    .padding(.horizontal, SongbirdSpacing.page)
                    .revealSlot(Self.firstSlot(.albums) + slot)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in
                            HomeAlbumTile(album: album)
                                .offlineDimmed(
                                    onPhone.map { !$0.holds(album: album) } ?? false, opening: AnyHashable(album)
                                )
                                .revealSlot(Self.firstSlot(.albums) + slot + 1 + index)
                        }
                    }
                    .padding(.horizontal, SongbirdSpacing.page)
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                // Bound taps while letting artwork shadows draw outside the scroll view.
                .contentShape(.rect)
            }
        }
    }

    private var recentlyPlayed: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    sectionTitle(String(localized: "Recently played"))
                    Spacer(minLength: 12)
                    seeAll
                }
                VStack(alignment: .leading, spacing: 0) {
                    sectionTitle(String(localized: "Recently played"))
                    seeAll
                }
            }
            .padding(.horizontal, SongbirdSpacing.page)
            .revealSlot(Self.firstSlot(.recentlyPlayed))

            LazyVStack(spacing: 0) {
                let visible =
                    showsAllRecentPlays ? feed.recentlyPlayed : Array(feed.recentlyPlayed.prefix(Self.recentPlaysShown))
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, recent in
                    recentRow(recent)
                        .revealSlot(Self.firstSlot(.recentlyPlayed) + 1 + index)
                        // See all lets the rest rise in one by one below the first four.
                        .transition(seeAllTransition(index))
                }
            }
            .padding(.leading, SongbirdSpacing.page)
        }
        .frame(maxWidth: usesGrid ? 900 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func seeAllTransition(_ index: Int) -> AnyTransition {
        let timing = PlaceholderRevealTiming.standard
        guard !reduceMotion else { return .opacity }
        return AnyTransition.opacity.combined(with: .offset(y: timing.rise))
            .animation(
                .smooth(duration: timing.rowDuration).delay(
                    timing.delay(slot: index - Self.recentPlaysShown, reduceMotion: false)))
    }

    private var jumpColumnCount: Int {
        if dynamicTypeSize.isAccessibilitySize { return 1 }
        return usesGrid ? max(1, min(3, Int((max(0, availableWidth - 2 * SongbirdSpacing.page) + 10) / 230))) : 2
    }

    private var hasMoreRecentPlays: Bool {
        !showsAllRecentPlays && feed.recentlyPlayed.count > Self.recentPlaysShown
    }

    private static let recentPlaysShown = 4

    private var seeAll: some View {
        SectionHeadingAction(title: String(localized: "See all")) {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { showsAllRecentPlays = true }
        }
        .opacity(hasMoreRecentPlays ? 1 : 0)
        .disabled(!hasMoreRecentPlays)
        .accessibilityHidden(!hasMoreRecentPlays)
        .accessibilityLabel("See all recently played songs")
    }

    private func recentRow(_ recent: RecentPlay) -> some View {
        HomeRecentSongRow(
            recent: recent, now: now, play: { playSong(recent.song) },
            showsSongContextMenus: showsSongContextMenus
        )
    }

    private func sectionTitle(_ title: String) -> some View {
        SectionHeading(title: title)
    }
}
