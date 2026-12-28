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
    /// These sections are one half of a pair (`pairedRows`) of so many rows, for the placeholder that stands in for it.
    var rowsOfPair: Int?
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
    @Environment(\.widePage) private var widePage
    @Environment(\.widePageWidth) private var widePageWidth
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measuredWidth: CGFloat?
    /// The height of a song's row where Jump back in stands beside Recently played.
    @State private var pairedRowHeight = WidePage.rowHeight

    /// Until it has measured itself, a tablet's page is about as wide as the one before it.
    private var availableWidth: CGFloat { widePageWidth ?? measuredWidth ?? widePage?.width ?? 390 }
    private var usesGrid: Bool { usesWideContent }
    /// A phone on its side shows every mix in its grid; an upright phone and a tablet show the first few.
    private var usesMixGrid: Bool { usesGrid && !usesTabletLayout }
    private var mixColumnCount: Int {
        let minimumWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 340 : 240
        return max(1, Int((max(0, availableWidth - 2 * pageMargin) + 16) / (minimumWidth + 16)))
    }
    private var mixWidth: CGFloat {
        let maximumWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 400 : 300
        return min(
            maximumWidth,
            max(
                0,
                (availableWidth - 2 * pageMargin - CGFloat(mixColumnCount - 1) * 16) / CGFloat(mixColumnCount)
            ))
    }
    private var mixColumns: [GridItem] {
        Array(repeating: GridItem(.fixed(mixWidth), spacing: 16, alignment: .top), count: mixColumnCount)
    }
    private static let mixCardSpacing: CGFloat = 16

    /// The rows of a tablet's mix cards: each full from margin to margin, so none is cut off at the page's edge.
    private func mixShape(count: Int) -> (columns: Int, rows: Int) {
        widePage?.mixCards(count: count, fitting: mixColumnCount)
            ?? (columns: max(1, min(count, mixColumnCount)), rows: 1)
    }

    /// A card of an upright phone's row or of a tablet's grid.
    private func mixCardSize(count: Int) -> CGSize {
        let room = availableWidth - 2 * pageMargin
        guard usesTabletLayout else {
            let side = dynamicTypeSize.isAccessibilitySize ? max(340, room) : 300
            return CGSize(width: side, height: side)
        }
        let width = WidePage.columnWidth(
            in: room, columns: mixShape(count: count).columns, spacing: Self.mixCardSpacing)
        return CGSize(width: width, height: min(width, 320))
    }

    private func tabletMixColumns(_ card: CGSize, count: Int) -> [GridItem] {
        Array(
            repeating: GridItem(.fixed(card.width), spacing: Self.mixCardSpacing, alignment: .top),
            count: mixShape(count: count).columns)
    }

    var body: some View {
        let _ = DebugBodyCount.tick("HomeSections")
        sections
            // The width the page offers and never more: the cards are sized by this number, so one guess too wide made
            // the sections wider than the page, and measuring them confirmed it.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.width
            } action: { width in
                // Where the page says how wide it is this isn't used, and it changed with every frame the page took to
                // make room for the sidebar: all the sections were built again each time.
                if widePageWidth == nil { measuredWidth = width }
            }
    }

    private var sections: some View {
        Group {
            if usesTabletLayout {
                HomeSectionStack(
                    spacing: usesGrid ? 22 : 24, margin: pageMargin,
                    pairs: rowsOfPair == nil && pairedRows != nil
                ) { eachSection }
            } else {
                VStack(alignment: .leading, spacing: usesGrid ? 22 : 24) { eachSection }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: loadingSections)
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
        // `home-recently-played` opens Recently played's own page the same way.
        .task(id: feed.recentlyPlayed.count) {
            guard UITestSupport.route?.name == "home-recently-played", !UITestRouteSession.shared.isFinished,
                !feed.recentlyPlayed.isEmpty, accounts != nil, router != nil
            else { return }
            openRecentPlays()
            UITestRouteSession.shared.loaded("home-recently-played")
        }
        #endif
    }

    private var eachSection: some View {
        ForEach([HomeLoadingSection.mixes, .recentlyPlayed, .releases, .jumpBackIn, .albums], id: \.self) { section in
            sectionContent(section)
                .id(section)
                .layoutValue(key: HomeSectionKey.self, value: section)
        }
    }

    /// The rows Recently played and Jump back in both have where they stand beside each other: on a wide, low page
    /// that shows both. Nil where they are under each other.
    private var pairedRows: Int? {
        if let rowsOfPair { return rowsOfPair }
        guard let widePage, widePage.pairsSections, !dynamicTypeSize.isAccessibilitySize,
            isShown(.recentlyPlayed), isShown(.jumpBackIn)
        else { return nil }
        // With more sections under them they stay short, and those begin on the first screen.
        guard !isShown(.releases), !isShown(.albums) else { return 4 }
        let mixCount = storedMixes?.count ?? feed.madeForYou.count
        return widePage.pairedRows(
            underCards: isShown(.mixes) ? mixCardSize(count: mixCount == 0 ? .max : mixCount).height : 0,
            songs: feed.recentlyPlayed.isEmpty ? .max : feed.recentlyPlayed.count,
            tiles: feed.jumpBackIn.isEmpty ? .max : feed.jumpBackIn.count)
    }

    /// Whether a section has its place on the page, with something in it, loading or saved empty.
    private func isShown(_ section: HomeLoadingSection) -> Bool {
        loadingSections.contains(section) || emptySections.contains(section) || hasContent(section)
    }

    @ViewBuilder
    private func sectionContent(_ section: HomeLoadingSection) -> some View {
        let isLoading = loadingSections.contains(section)
        if emptySections.contains(section), !isLoading, !hasContent(section) {
            HomeSkeleton(now: now, section: section, isStill: true, rowsOfPair: pairedRows)
                .transition(.opacity)
        } else if isLoading || hasContent(section) {
            PlaceholderReveal(isPlaceholder: isLoading, alignment: .leading) {
                if !isLoading { loadedContent(section) }
            } placeholder: {
                HomeSkeleton(now: now, section: section, rowsOfPair: pairedRows)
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
                albumRow(String(localized: "Recently added"), albums: feed.albums.recentlyAdded, slot: 0) {
                    router?.show(LibraryChipPage(selection: .albums, visitAlbumSort: .recentlyAdded))
                }
                albumRow(String(localized: "Most played"), albums: feed.albums.mostPlayed, slot: 4) {
                    router?.show(LibraryChipPage(selection: .albums, visitAlbumSort: .mostPlayed))
                }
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

    /// How many of the mixes stand on Home. A tablet shows those that fill its rows.
    private func shownMixLimit(count: Int, phone: Int) -> Int {
        guard usesTabletLayout else { return phone }
        let shape = mixShape(count: count)
        return shape.columns * shape.rows
    }

    private func storedMadeForYou(_ allMixes: [HomeStoredMix]) -> some View {
        let limit = shownMixLimit(count: allMixes.count, phone: Self.storedMixLimit)
        let mixes = Array(allMixes.prefix(limit))
        let card = mixCardSize(count: allMixes.count)
        return VStack(alignment: .leading, spacing: 12) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        storedMixHeading(allMixes, shown: limit)
                        if !usesGrid { AllstarrBrandChip() }
                    }
                    .padding(.horizontal, pageMargin)
                } else {
                    HStack(alignment: .center) {
                        storedMixHeading(allMixes, shown: limit)
                        Spacer(minLength: 8)
                        if !usesGrid { AllstarrBrandChip() }
                    }
                    .padding(.horizontal, pageMargin)
                }
            }
            .revealSlot(Self.firstSlot(.mixes))
            if usesGrid {
                LazyVGrid(
                    columns: usesMixGrid ? mixColumns : tabletMixColumns(card, count: allMixes.count),
                    alignment: .leading, spacing: 16
                ) {
                    ForEach(Array(mixes.enumerated()), id: \.element.id) { index, mix in
                        HomeStoredMixCard(
                            mix: mix,
                            width: usesMixGrid ? mixWidth : card.width,
                            height: usesMixGrid ? nil : card.height,
                            isGridTile: true,
                            isLoading: loadingMixID == mix.id,
                            open: { openStoredMix(mix) },
                            play: { playStoredMix(mix) }
                        )
                        .offlineDimmed(isUnavailable(mix)) { openStoredMix(mix) }
                        .revealSlot(Self.firstSlot(.mixes) + 1 + index)
                    }
                }
                .padding(.horizontal, pageMargin)
            } else {
                ScrollView(.horizontal) {
                    ShelfStack(spacing: 14) {
                        ForEach(Array(mixes.enumerated()), id: \.element.id) { index, mix in
                            HomeStoredMixCard(
                                mix: mix,
                                width: card.width,
                                height: card.height,
                                isLoading: loadingMixID == mix.id,
                                open: { openStoredMix(mix) },
                                play: { playStoredMix(mix) }
                            )
                            .offlineDimmed(isUnavailable(mix)) { openStoredMix(mix) }
                            .revealSlot(Self.firstSlot(.mixes) + 1 + index)
                        }
                    }
                    .padding(.horizontal, pageMargin)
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
    private func storedMixHeading(_ mixes: [HomeStoredMix], shown: Int) -> some View {
        let title = madeForYouTitle(opensList: mixes.count > 2, showsMore: mixes.count > shown)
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
        if opensList, !usesMixGrid || showsMore { opens = { openMadeForYou() } }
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
        let count = feed.madeForYou.count
        let mixes = Array(feed.madeForYou.prefix(shownMixLimit(count: count, phone: count)))
        let card = mixCardSize(count: count)
        return VStack(alignment: .leading, spacing: 12) {
            madeForYouTitle(opensList: count > 2)
                .padding(.horizontal, pageMargin)
                .revealSlot(Self.firstSlot(.mixes))
            if usesGrid {
                LazyVGrid(
                    columns: usesMixGrid ? mixColumns : tabletMixColumns(card, count: count),
                    alignment: .leading, spacing: 16
                ) {
                    ForEach(Array(mixes.enumerated()), id: \.element.id) { index, mix in
                        HomeMixCard(
                            mix: mix, width: usesMixGrid ? mixWidth : card.width,
                            height: usesMixGrid ? nil : card.height, isGridTile: true, play: { playMix(mix) }
                        )
                        .offlineDimmed(onPhone.map { !$0.holds(mix: mix) } ?? false, opening: AnyHashable(mix))
                        .revealSlot(Self.firstSlot(.mixes) + 1 + index)
                    }
                }
                .padding(.horizontal, pageMargin)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(mixes.enumerated()), id: \.element.id) { index, mix in
                            HomeMixCard(
                                mix: mix,
                                width: card.width,
                                height: card.height,
                                play: { playMix(mix) }
                            )
                            .offlineDimmed(onPhone.map { !$0.holds(mix: mix) } ?? false, opening: AnyHashable(mix))
                            .revealSlot(Self.firstSlot(.mixes) + 1 + index)
                        }
                    }
                    .padding(.horizontal, pageMargin)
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
        // Beside Recently played it has as many rows, each as tall as a song's with the gap under it: the first tile
        // starts level with the first song's cover, and each ends on the line under a song.
        let pairedRows = pairedRows
        let gap: CGFloat = pairedRows != nil ? 8 : usesGrid ? 10 : 8
        return VStack(alignment: .leading, spacing: pairedRows != nil ? 14 : 10) {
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
                showsArrow: !usesMixGrid
            )
            .revealSlot(Self.firstSlot(.jumpBackIn))
            let shown = feed.jumpBackIn.prefix(pairedRows.map { $0 * 2 } ?? 6)
            let tiles = ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                HomeJumpBackInTile(item: item, now: now, height: pairedRows == nil ? nil : pairedRowHeight - gap)
                    .offlineDimmed(onPhone.map { !$0.holds(item) } ?? false, opening: item.page)
                    .revealSlot(Self.firstSlot(.jumpBackIn) + 1 + index)
            }
            if usesTabletLayout {
                // All of them at any time: a lazy grid drops the tiles that the section takes below the window's edge
                // before it has gone there.
                HomeTileGrid(columns: jumpColumnCount, gap: usesGrid ? 10 : 8, rowGap: gap) { tiles }
            } else {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: usesGrid ? 10 : 8), count: jumpColumnCount),
                    spacing: gap
                ) { tiles }
            }
        }
        .padding(.horizontal, pageMargin)
        .modifier(HomeSectionMove(isPaired: pairedRows != nil))
    }

    @ViewBuilder
    private func albumRow(
        _ title: String, albums: [AlbumSummary], slot: Int, opens: (@MainActor () -> Void)? = nil
    ) -> some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title: title, opens: opens)
                    .padding(.horizontal, pageMargin)
                    .revealSlot(Self.firstSlot(.albums) + slot)
                ScrollView(.horizontal) {
                    ShelfStack(spacing: 12) {
                        ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in
                            HomeAlbumTile(album: album)
                                .offlineDimmed(
                                    onPhone.map { !$0.holds(album: album) } ?? false, opening: AnyHashable(album)
                                )
                                .revealSlot(Self.firstSlot(.albums) + slot + 1 + index)
                        }
                    }
                    .padding(.horizontal, pageMargin)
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
        // Four rows, as on a phone, in as many columns as there is room for; one column beside Jump back in.
        let pairedRows = pairedRows
        let width = pairedRows != nil ? widePage?.halfWidth : widePage?.contentWidth
        let columns =
            pairedRows != nil
            ? 1
            : WidePage.songColumns(in: width ?? 0, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        let songs = Array(feed.recentlyPlayed.prefix(pairedRows ?? 4 * columns))
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeading(title: String(localized: "Recently played"), opens: openRecentPlays)
                .padding(.horizontal, pageMargin)
                .revealSlot(Self.firstSlot(.recentlyPlayed))
            SongColumns(items: songs, width: width, isLazy: widePage == nil) { index, recent in
                recentRow(recent)
                    .revealSlot(Self.firstSlot(.recentlyPlayed) + 1 + index % 4)
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: { height in
                // Larger text makes a song's row taller, and the tiles beside it follow.
                if let pairedRows, songs.count == pairedRows { pairedRowHeight = height / CGFloat(pairedRows) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openRecentPlays() {
        guard let accounts, let router else { return }
        router.show(
            RecentPlaysDestination(
                source: HomeSourceID(
                    accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
                    capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities),
                plays: feed.recentlyPlayed))
    }

    private var jumpColumnCount: Int {
        if dynamicTypeSize.isAccessibilitySize { return 1 }
        if pairedRows != nil { return 2 }
        return usesGrid ? max(1, min(3, Int((max(0, availableWidth - 2 * pageMargin) + 10) / 230))) : 2
    }

    private func recentRow(_ recent: RecentPlay) -> some View {
        HomeRecentSongRow(
            recent: recent, now: now, play: { playSong(recent.song) },
            showsSongContextMenus: showsSongContextMenus,
            // Beside other rows, all of them stand on the same lines.
            keepsToOneLine: widePage != nil
        )
    }
}

private struct HomeSectionKey: LayoutValueKey {
    static let defaultValue: HomeLoadingSection? = nil
}

/// Home's sections on a tablet: one under the other, and on a wide page Jump back in beside Recently played. One layout for
/// both, so that a section goes to its other place when the sidebar opens or closes: moved between stacks, both were
/// built anew at that moment, their covers with them.
private struct HomeSectionStack: Layout {
    let spacing: CGFloat
    /// What every section brings at both of its sides.
    let margin: CGFloat
    let pairs: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: frames(of: subviews, width: width).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(of: subviews, width: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    private func frames(of subviews: Subviews, width: CGFloat) -> [CGRect] {
        func height(_ subview: LayoutSubview, _ width: CGFloat) -> CGFloat {
            subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        let left = subviews.firstIndex { pairs && $0[HomeSectionKey.self] == .recentlyPlayed }
        let right = subviews.firstIndex { pairs && $0[HomeSectionKey.self] == .jumpBackIn }
        // Both halves bring the margin that is between them.
        let half = WidePage.columnWidth(in: width - 2 * margin, columns: 2, spacing: margin) + 2 * margin
        var frames = subviews.map { _ in CGRect.zero }
        var y: CGFloat = 0
        for index in subviews.indices where index != right || left == nil {
            var bottom = y
            if index == left, let right {
                frames[index] = CGRect(x: 0, y: y, width: half, height: height(subviews[index], half))
                frames[right] = CGRect(x: width - half, y: y, width: half, height: height(subviews[right], half))
                bottom = max(frames[index].maxY, frames[right].maxY)
            } else {
                frames[index] = CGRect(x: 0, y: y, width: width, height: height(subviews[index], width))
                bottom = frames[index].maxY
            }
            y = bottom + spacing
        }
        return frames
    }
}

/// How Jump back in gets from beside Recently played to under it and back. The way leads across the songs, so it is faded
/// out for most of it, and it goes as one piece: each title and tile had a way of its own.
private struct HomeSectionMove: ViewModifier {
    let isPaired: Bool
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if usesTabletLayout {
            content
                .geometryGroup()
                .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? false : isPaired) { section, opacity in
                    section.opacity(opacity)
                } keyframes: { _ in
                    LinearKeyframe(0, duration: 0.1)
                    // Until the tiles are nearly in their new columns.
                    LinearKeyframe(0, duration: 0.2)
                    LinearKeyframe(1, duration: 0.2)
                }
        } else {
            content
        }
    }
}

/// Tiles of one width in rows, all of them there at any time.
private struct HomeTileGrid: Layout {
    let columns: Int
    let gap: CGFloat
    let rowGap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let heights = rowHeights(of: subviews, width: width)
        return CGSize(width: width, height: heights.reduce(0, +) + rowGap * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let tile = WidePage.columnWidth(in: bounds.width, columns: columns, spacing: gap)
        var y = bounds.minY
        for (row, height) in rowHeights(of: subviews, width: bounds.width).enumerated() {
            for column in 0..<columns where row * columns + column < subviews.count {
                subviews[row * columns + column].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (tile + gap), y: y + height / 2), anchor: .leading,
                    proposal: ProposedViewSize(width: tile, height: nil))
            }
            y += height + rowGap
        }
    }

    private func rowHeights(of subviews: Subviews, width: CGFloat) -> [CGFloat] {
        let tile = ProposedViewSize(
            width: WidePage.columnWidth(in: width, columns: columns, spacing: gap), height: nil)
        return stride(from: 0, to: subviews.count, by: columns).map { first in
            subviews[first..<min(first + columns, subviews.count)].map { $0.sizeThatFits(tile).height }.max() ?? 0
        }
    }
}
