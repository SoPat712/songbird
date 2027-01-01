import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// A year's Recap: the year's listening read top to bottom like a story, set against the year before.
struct ListeningRecapPage: View {
    let initialYear: Int?
    var context = ListeningContext.browse
    @Environment(AccountManager.self) private var accounts
    @State private var model = ListeningModel()
    @State private var chosenYear: Int?

    var body: some View {
        let source = currentSource
        let connection = accounts.currentMusicConnection?.jellyfin.flatMap { $0.isAllstarr ? $0 : nil }
        let year = chosenYear ?? initialYear ?? ListeningFormatting.defaultRecapYear()
        let request = ListeningStatsRequest(year: year)
        let isCurrent = model.source == source
        let previous = isCurrent ? model.stats[ListeningStatsRequest(year: year - 1)] : nil
        ListeningRecapContent(
            year: Binding(get: { year }, set: { chosenYear = $0 }),
            years: Self.years(year: year, previous: previous, loaded: isCurrent ? Array(model.stats.values) : []),
            stats: isCurrent ? model.stats[request] : nil,
            previous: previous,
            isLoading: !isCurrent || model.loadingStats.contains(request),
            hasError: isCurrent && model.failedStats.contains(request),
            isUnavailable: !source.supportsStats || (isCurrent && model.unavailableStats.contains(request)),
            refresh: {
                guard source == currentSource else { return }
                await model.loadRecap(year: year)
            }
        )
        .environment(\.listeningContext, context)
        .environment(\.listeningSource, source.home)
        #if DEBUG
        .debugRouteLoaded("for-you-recap", when: isCurrent && model.stats[request] != nil)
        #endif
        .task(id: ListeningTaskID(source: source, request: request)) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled, source == currentSource else { return }
            model.use(connection: connection, source: source)
            await model.loadRecap(year: year)
        }
    }

    /// The years to pick from: every year with counted plays, the year on show, and the year before when it had any.
    static func years(year: Int, previous: ListeningStats?, loaded: [ListeningStats]) -> [Int] {
        var years = Set(ListeningFormatting.recapYears(loaded))
        years.insert(year)
        if (previous?.playCount ?? 0) > 0 { years.insert(year - 1) }
        return years.sorted(by: >)
    }

    private var currentSource: ForYouSourceID {
        accounts.currentForYouSource
    }
}

struct ListeningRecapContent: View {
    @Binding var year: Int
    let years: [Int]
    let stats: ListeningStats?
    var previous: ListeningStats?
    var isLoading = false
    var hasError = false
    var isUnavailable = false
    var now = Date.now
    let refresh: @MainActor () async -> Void
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 64

    private var isThisYear: Bool { year == calendar.component(.year, from: now) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, pageMargin)
                if years.count > 1 {
                    ListeningChips(options: years, selection: $year, title: { String($0) })
                        .padding(.top, 14)
                }
                if isUnavailable {
                    ListeningMessage(
                        title: String(localized: "Recap isn't available"),
                        detail: String(localized: "Your server doesn't share listening stats yet."), symbol: "calendar"
                    )
                } else {
                    PlaceholderReveal(isPlaceholder: stats == nil && isLoading, alignment: .leading, spacing: 20) {
                        if let stats {
                            if stats.isEmpty {
                                ListeningMessage(
                                    title: String(localized: "No plays in \(String(year))"),
                                    detail: isThisYear
                                        ? String(
                                            localized: "Play some music and your Recap will build as the year goes on.")
                                        : String(localized: "allstarr didn't count any plays that year."),
                                    symbol: "calendar"
                                )
                                .revealSlot(0)
                            } else {
                                story(stats)
                            }
                            if hasError {
                                ForYouSectionMessage(
                                    title: String(localized: "Couldn't update your Recap"),
                                    detail: String(localized: "Check your connection and try again."), retry: refresh
                                )
                                .padding(.horizontal, pageMargin)
                            }
                        } else if hasError {
                            ForYouSectionMessage(
                                title: String(localized: "Couldn't load your Recap"),
                                detail: String(localized: "Check your connection and try again."), retry: refresh
                            )
                            .padding(.horizontal, pageMargin)
                            .revealSlot(0)
                        }
                    } placeholder: {
                        skeleton
                    }
                    .padding(.top, 18)
                }
            }
            .padding(.top, 2)
            .padding(.bottom, 32)
            .phoneLandscapeReadingWidth()
        }
        .refreshesItself { await refresh() }
        .listeningPageBackground()
        .navigationTitle("Recap")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("RECAP")
                .font(.footnote.weight(.semibold))
                .tracking(0.4)
                .foregroundStyle(.secondary)
            Text(
                isThisYear
                    ? String(localized: "\(String(year)) so far", comment: "The Recap of the year still under way.")
                    : String(year)
            )
            .font(.largeTitle.bold())
            .accessibilityAddTraits(.isHeader)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func story(_ stats: ListeningStats) -> some View {
        hero(stats)
            .revealSlot(0)
        if usesColumns {
            PairedCards(spacing: 20) { cards(stats) }
                .padding(.horizontal, pageMargin)
        } else {
            cards(stats)
        }
        days(stats)
            .revealSlot(7)
        if let previous, previous.playCount > 0 {
            comparison(stats, previous: previous)
                .padding(.horizontal, usesColumns ? pageMargin : 0)
                .revealSlot(8)
        }
    }

    /// A card says a few short things: on a wide page two stand beside each other. In a small window or beside an open
    /// sidebar a song's name got so little of its card that it broke after every other letter.
    private var usesColumns: Bool {
        guard let widePage, !dynamicTypeSize.isAccessibilitySize else { return false }
        return widePage.contentWidth >= 720
    }

    @ViewBuilder
    private func cards(_ stats: ListeningStats) -> some View {
        if let song = stats.topSongs.first {
            topSongs(song, rest: Array(stats.topSongs.dropFirst().prefix(4)))
                .revealSlot(1)
        }
        if let artist = stats.topArtists.first {
            topArtists(artist, rest: Array(stats.topArtists.dropFirst().prefix(4)), total: stats.playCount)
                .revealSlot(2)
        }
        if let album = stats.topAlbums.first {
            topAlbums(album, rest: Array(stats.topAlbums.dropFirst().prefix(4)))
                .revealSlot(3)
        }
        let months = ListeningCharts.months(stats.timeline, unit: stats.timelineUnit, calendar: calendar)
        if months.count > 1 {
            monthByMonth(months)
                .revealSlot(4)
        }
        if !stats.newArtists.isEmpty {
            newArtists(stats)
                .revealSlot(5)
        }
        if !stats.topGenres.isEmpty {
            storyCard(String(localized: "Your genres")) {
                if let genre = stats.topGenres.first {
                    Text("You played more \(ListeningFormatting.tagName(genre.name)) than anything else.")
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                ListeningGenreList(genres: stats.topGenres, limit: 5, showsTitle: false)
            }
            .revealSlot(6)
        }
    }

    // MARK: The story's parts

    private func hero(_ stats: ListeningStats) -> some View {
        let minutes = ListeningFormatting.wholeMinutes(stats.estimatedTime ?? 0)
        let usesTime = minutes > 0
        let figure = usesTime ? minutes : stats.playCount
        let change =
            usesTime
            ? ListeningFormatting.change(from: previous?.estimatedTime, to: stats.estimatedTime)
            : ListeningFormatting.change(from: previous.map { Double($0.playCount) }, to: Double(stats.playCount))
        return VStack(alignment: .leading, spacing: 4) {
            Text(usesTime ? String(localized: "You listened for") : String(localized: "You played"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text(figure.formatted())
                .font(.system(size: heroSize, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                // Smaller only for a number too wide for the card, never for one the page offers too little height.
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.numericText())
            Text(unit(usesTime: usesTime, count: figure))
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
            Text(summary(stats))
                .font(.body)
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            if let change {
                ListeningChangeBadge(change: change, comparedWith: String(year - 1), onAccent: true)
                    .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            LinearGradient(
                colors: [SongbirdColor.accentFill, SongbirdColor.accentFill.opacity(0.78)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ),
            in: .rect(cornerRadius: SongbirdRadius.cardLarge)
        )
        .padding(.horizontal, pageMargin)
        .accessibilityElement(children: .combine)
    }

    private func unit(usesTime: Bool, count: Int) -> String {
        if usesTime {
            return count == 1
                ? String(localized: "minute", comment: "Under the Recap's big number.")
                : String(localized: "minutes", comment: "Under the Recap's big number.")
        }
        return count == 1
            ? String(localized: "song", comment: "Under the Recap's big number.")
            : String(localized: "songs", comment: "Under the Recap's big number.")
    }

    /// "1,204 plays, 380 songs, and 120 artists."
    private func summary(_ stats: ListeningStats) -> String {
        var parts = [ListeningFormatting.plays(stats.playCount)]
        if let songs = stats.uniqueSongs { parts.append(ListeningFormatting.songs(songs)) }
        if let artists = stats.uniqueArtists { parts.append(ListeningFormatting.artists(artists)) }
        return parts.formatted(.list(type: .and))
    }

    private func topSongs(_ song: ListeningStats.Song, rest: [ListeningStats.Song]) -> some View {
        storyCard(String(localized: "Your top song")) {
            ListeningItemLink(value: ListeningLinks.song(song)) {
                heroItem(
                    title: MediaTitleFormatting.song(song.title),
                    subtitle: song.artist.map { MediaTitleFormatting.artist($0) },
                    detail: Self.times(song.playCount), artworkURL: song.artworkURL
                )
            }
            if !rest.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rest.enumerated()), id: \.offset) { index, song in
                        ListeningItemLink(value: ListeningLinks.song(song)) {
                            ListeningSongRow(
                                rank: index + 2,
                                track: PlayableTrack(
                                    id: song.id ?? "", title: song.title, artist: song.artist ?? "",
                                    artistId: song.artistId,
                                    album: song.album, albumId: song.albumId, artworkURL: song.artworkURL
                                ),
                                trailing: ListeningFormatting.plays(song.playCount)
                            )
                        }
                    }
                }
            }
        }
    }

    private func topArtists(_ artist: ListeningStats.Artist, rest: [ListeningStats.Artist], total: Int) -> some View {
        let share = total > 0 ? Double(artist.playCount) / Double(total) : 0
        return storyCard(String(localized: "Your top artist")) {
            ListeningItemLink(value: ListeningLinks.artist(artist)) {
                heroItem(
                    title: MediaTitleFormatting.artist(artist.name), subtitle: nil,
                    detail: share >= 0.01
                        ? String(
                            localized:
                                "\(ListeningFormatting.plays(artist.playCount)) · \(ListeningFormatting.percent(share)) of your listening"
                        )
                        : ListeningFormatting.plays(artist.playCount),
                    artworkURL: artist.artworkURL, isArtist: true
                )
            }
            if !rest.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rest.enumerated()), id: \.offset) { index, artist in
                        ListeningItemLink(value: ListeningLinks.artist(artist)) {
                            ListeningRankRow(
                                rank: index + 2, title: MediaTitleFormatting.artist(artist.name),
                                playCount: artist.playCount, artworkURL: artist.artworkURL, isArtist: true
                            )
                        }
                    }
                }
            }
        }
    }

    private func topAlbums(_ album: ListeningStats.Album, rest: [ListeningStats.Album]) -> some View {
        storyCard(String(localized: "Your top album")) {
            ListeningItemLink(value: ListeningLinks.album(album)) {
                heroItem(
                    title: MediaTitleFormatting.album(album.title),
                    subtitle: album.artist.map { MediaTitleFormatting.artist($0) },
                    detail: Self.times(album.playCount), artworkURL: album.artworkURL
                )
            }
            if !rest.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rest.enumerated()), id: \.offset) { index, album in
                        ListeningItemLink(value: ListeningLinks.album(album)) {
                            ListeningRankRow(
                                rank: index + 2, title: MediaTitleFormatting.album(album.title),
                                subtitle: album.artist.map { MediaTitleFormatting.artist($0) },
                                playCount: album.playCount, artworkURL: album.artworkURL
                            )
                        }
                    }
                }
            }
        }
    }

    private func monthByMonth(_ months: [ListeningStats.Bucket]) -> some View {
        storyCard(String(localized: "Month by month")) {
            if let best = months.max(by: { $0.playCount < $1.playCount }), best.playCount > 0 {
                Text(
                    "\(ListeningFormatting.month(best.start)) was your biggest month, with \(ListeningFormatting.plays(best.playCount))."
                )
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            }
            ListeningTimelineChart(buckets: months, unit: .month)
        }
    }

    private func newArtists(_ stats: ListeningStats) -> some View {
        let count = stats.newArtistCount ?? stats.newArtists.count
        return storyCard(String(localized: "New to you")) {
            Text("You found \(ListeningFormatting.artists(count)) you'd never played before.")
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            ListeningCarousel(items: Array(stats.newArtists.prefix(12)), inset: 16) { index, artist in
                ListeningItemLink(value: ListeningLinks.artist(artist)) {
                    ListeningCoverCard(
                        title: MediaTitleFormatting.artist(artist.name),
                        subtitle: artist.firstPlayAt.map { ListeningFormatting.month($0) }
                            ?? ListeningFormatting.plays(artist.playCount),
                        artworkURL: artist.artworkURL, isArtist: true, rank: index + 1
                    )
                }
            }
            .padding(.horizontal, -16)
        }
    }

    private func days(_ stats: ListeningStats) -> some View {
        var tiles: [ListeningTile] = []
        if let active = stats.activeDays {
            tiles.append(
                ListeningTile(
                    id: "active", title: String(localized: "Active days"), value: ListeningFormatting.count(active),
                    detail: daysInYear.map {
                        String(localized: "of \($0)", comment: "Active days out of the days in the year.")
                    },
                    symbol: "calendar"
                ))
        }
        if let streak = stats.longestStreakDays, streak > 0 {
            tiles.append(
                ListeningTile(
                    id: "streak", title: String(localized: "Longest streak"), value: ListeningFormatting.days(streak),
                    detail: String(localized: "Listening every day"), symbol: "bolt.fill"
                ))
        }
        if let day = stats.biggestDay, day.playCount > 0 {
            tiles.append(
                ListeningTile(
                    id: "biggest-day", title: String(localized: "Biggest day"),
                    value: ListeningFormatting.plays(day.playCount),
                    detail: ListeningFormatting.day(day.start), symbol: "flame.fill"
                ))
        }
        if let peak = stats.peakHour {
            tiles.append(
                ListeningTile(
                    id: "peak-hour", title: String(localized: "Favorite hour"), value: ListeningFormatting.hour(peak),
                    detail: ListeningFormatting.partOfDayName(peak), symbol: "clock.fill"
                ))
        }
        return VStack(alignment: .leading, spacing: 12) {
            if !tiles.isEmpty {
                ListeningSectionTitle(title: String(localized: "Your days"))
                ListeningTileGrid(tiles: tiles)
            }
        }
        .padding(.horizontal, pageMargin)
    }

    /// The days the Recap's year has had: all of them for a past year, up to today for this one.
    private var daysInYear: Int? {
        if isThisYear { return calendar.ordinality(of: .day, in: .year, for: now) }
        guard let date = calendar.date(from: DateComponents(year: year, month: 7, day: 1)) else { return nil }
        return calendar.range(of: .day, in: .year, for: date)?.count
    }

    private func comparison(_ stats: ListeningStats, previous: ListeningStats) -> some View {
        let layout =
            usesColumns ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 0))
        return storyCard(String(localized: "Compared with \(String(year - 1))")) {
            layout {
                comparisonRow(
                    String(localized: "Plays"), current: Double(stats.playCount), previous: Double(previous.playCount),
                    value: ListeningFormatting.count(stats.playCount)
                )
                if let time = stats.estimatedTime, time > 0 {
                    comparisonRow(
                        String(localized: "Listening time"), current: time, previous: previous.estimatedTime,
                        value: ListeningFormatting.time(time)
                    )
                }
                if let songs = stats.uniqueSongs {
                    comparisonRow(
                        String(localized: "Songs"), current: Double(songs),
                        previous: previous.uniqueSongs.map(Double.init),
                        value: ListeningFormatting.count(songs)
                    )
                }
                if let artists = stats.uniqueArtists {
                    comparisonRow(
                        String(localized: "Artists"), current: Double(artists),
                        previous: previous.uniqueArtists.map(Double.init),
                        value: ListeningFormatting.count(artists)
                    )
                }
                if let active = stats.activeDays {
                    comparisonRow(
                        String(localized: "Active days"), current: Double(active),
                        previous: previous.activeDays.map(Double.init),
                        value: ListeningFormatting.count(active)
                    )
                }
            }
            if let line = topArtistLine(stats, previous: previous) {
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isThisYear {
                Text("This year's still going, so it's not quite a fair fight yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func comparisonRow(_ title: String, current: Double?, previous: Double?, value: String) -> some View {
        let change = ListeningFormatting.change(from: previous, to: current)
        // On a wide page the figures are columns: a name over its number, instead of one at each edge of the page.
        let layout =
            dynamicTypeSize.isAccessibilitySize || usesColumns
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(title)
                .font(usesColumns ? .subheadline : .body)
                .foregroundStyle(usesColumns ? Color.secondary : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value)
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                if let change {
                    ListeningChangeBadge(change: change)
                }
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func topArtistLine(_ stats: ListeningStats, previous: ListeningStats) -> String? {
        guard let before = previous.topArtists.first else { return nil }
        let name = MediaTitleFormatting.artist(before.name)
        if let current = stats.topArtists.first,
            current.name.localizedCaseInsensitiveCompare(before.name) == .orderedSame
        {
            return String(localized: "\(name) was your top artist in \(String(year - 1)) too.")
        }
        return String(localized: "In \(String(year - 1)), your top artist was \(name).")
    }

    // MARK: Building blocks

    private func storyCard<Content: View>(_ kicker: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kicker)
                .textCase(.uppercase)
                .font(.footnote.weight(.semibold))
                .tracking(0.4)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        // Beside another card it is as tall as that one, and the page has the margins.
        .frame(maxWidth: .infinity, maxHeight: usesColumns ? .infinity : nil, alignment: .topLeading)
        .padding(16)
        .listeningCard(cornerRadius: SongbirdRadius.cardLarge)
        .padding(.horizontal, usesColumns ? 0 : pageMargin)
        .modifier(ListeningStoryTransition())
    }

    private func heroItem(
        title: String, subtitle: String?, detail: String, artworkURL: URL?, isArtist: Bool = false
    ) -> some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            ListeningArtwork(
                name: title, url: artworkURL, isArtist: isArtist, size: 120, cornerRadius: SongbirdRadius.cover)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    static func times(_ count: Int) -> String {
        String(AttributedString(localized: "Played ^[\(count) time](inflect: true)").characters)
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 20) {
            RoundedRectangle(cornerRadius: SongbirdRadius.cardLarge)
                .fill(Color(.tertiarySystemFill))
                .frame(height: 240)
                .revealSlot(0)
            let layout =
                usesColumns ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 20))
            layout {
                ForEach(1..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: SongbirdRadius.cardLarge)
                        .fill(Color(.tertiarySystemFill))
                        .frame(height: usesColumns ? 440 : 210)
                        .revealSlot(index)
                }
            }
        }
        .padding(.horizontal, pageMargin)
        .shimmering()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your Recap")
    }
}

/// A rise or fall next to the year before, with an arrow so it never rests on color alone.
struct ListeningChangeBadge: View {
    let change: Double
    /// The year compared against, such as "2025".
    var comparedWith: String?
    /// White on the Recap's accent card rather than secondary text.
    var onAccent = false

    var body: some View {
        let isEven = abs(change) < 0.005
        HStack(spacing: 4) {
            Image(systemName: isEven ? "equal" : (change > 0 ? "arrow.up.right" : "arrow.down.right"))
                .font(.caption.weight(.bold))
            Text(isEven ? String(localized: "Same") : ListeningFormatting.percentChange(change))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
            if let comparedWith {
                Text("vs \(comparedWith)", comment: "A change compared with the previous year.")
                    .font(.subheadline)
            }
        }
        .foregroundStyle(onAccent ? Color.white : Color.secondary)
        .padding(.horizontal, onAccent ? 10 : 0)
        .padding(.vertical, onAccent ? 4 : 0)
        .background(onAccent ? Color.white.opacity(0.18) : Color.clear, in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let amount = ListeningFormatting.percent(abs(change))
        if abs(change) < 0.005 {
            return comparedWith.map { String(localized: "The same as \($0)") } ?? String(localized: "The same")
        }
        if let comparedWith {
            return change > 0
                ? String(localized: "Up \(amount) from \(comparedWith)")
                : String(localized: "Down \(amount) from \(comparedWith)")
        }
        return change > 0 ? String(localized: "Up \(amount)") : String(localized: "Down \(amount)")
    }
}

/// Story cards settle into place as they scroll in, unless Reduce Motion is on.
private struct ListeningStoryTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.scrollTransition { effect, phase in
                effect
                    .opacity(phase.isIdentity ? 1 : 0.6)
                    .scaleEffect(phase.isIdentity ? 1 : 0.97)
            }
        }
    }
}
