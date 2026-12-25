import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// "Your listening": what the listener played over a period, as allstarr counted it.
struct ListeningStatsPage: View {
    var context = ListeningContext.browse
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @State private var model = ListeningModel()
    @State private var period = ListeningPeriod.month
    @State private var previousPeriod: ListeningPeriod?
    @State private var recentPlays: [AllstarrPlay]?
    @State private var historySource: ForYouSourceID?
    @State private var historyFailed = false
    @State private var historyLoadID = UUID()

    var body: some View {
        let source = currentSource
        let connection = accounts.currentMusicConnection?.jellyfin.flatMap { $0.isAllstarr ? $0 : nil }
        let request = ListeningStatsRequest(period: period)
        let isCurrent = model.source == source
        let stats = isCurrent ? model.stats[request] : nil
        let isLoading = !isCurrent || model.loadingStats.contains(request)
        // A period that hasn't loaded before keeps the last one up, dimmed, rather than flashing the skeleton.
        let held =
            stats == nil && isLoading && isCurrent
            ? previousPeriod.flatMap { model.stats[ListeningStatsRequest(period: $0)] }
            : nil
        ListeningStatsContent(
            period: $period,
            stats: stats ?? held,
            isStale: stats == nil && held != nil,
            isLoading: isLoading,
            hasError: isCurrent && model.failedStats.contains(request),
            isUnavailable: !source.supportsStats || (isCurrent && model.unavailableStats.contains(request)),
            showsTaste: source.supportsTaste,
            showsHistory: source.home.isAllstarr == true && source.capabilities?.supports(.history) == true,
            recentPlays: historySource == source ? recentPlays : nil,
            historyFailed: historySource == source && historyFailed,
            play: { track in
                guard source == currentSource, historySource == source else { return }
                player.play([track])
            },
            refresh: {
                guard source == currentSource else { return }
                async let stats: () = model.loadStats(request)
                async let history: () = loadHistory(source: source, connection: connection)
                _ = await (stats, history)
            }
        )
        .environment(\.listeningContext, context)
        .environment(\.listeningSource, source.home)
        .onChange(of: period) { old, _ in previousPeriod = old }
        #if DEBUG
        .debugRouteLoaded("for-you-listening", when: stats != nil)
        #endif
        .task(id: ListeningTaskID(source: source, request: request)) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled, source == currentSource else { return }
            model.use(connection: connection, source: source)
            await model.loadStats(request)
        }
        .task(id: source) { await loadHistory(source: source, connection: connection) }
    }

    private var currentSource: ForYouSourceID {
        accounts.currentForYouSource
    }

    private func loadHistory(source: ForYouSourceID, connection: JellyfinConnection?) async {
        guard !Task.isCancelled, source == currentSource else { return }
        let loadID = UUID()
        historyLoadID = loadID
        guard let connection, connection.isAllstarr,
            let history = AllstarrHistory(connection: connection, capabilities: source.capabilities)
        else {
            recentPlays = nil
            historySource = source
            historyFailed = false
            return
        }
        do {
            let plays = try await history.recentPlays(limit: 20).plays
            guard !Task.isCancelled, source == currentSource, historyLoadID == loadID else { return }
            recentPlays = plays
            historySource = source
            historyFailed = false
        } catch {
            guard !Task.isCancelled, source == currentSource, historyLoadID == loadID else { return }
            if historySource != source { recentPlays = nil }
            historySource = source
            historyFailed = true
        }
    }
}

struct ListeningStatsContent: View {
    @Binding var period: ListeningPeriod
    let stats: ListeningStats?
    /// The answer on show belongs to the period before, while this one loads.
    var isStale = false
    var isLoading = false
    var hasError = false
    var isUnavailable = false
    var showsTaste = false
    var showsHistory = false
    var recentPlays: [AllstarrPlay]? = nil
    var historyFailed = false
    var play: @MainActor (PlayableTrack) -> Void = { _ in }
    var recapYear = ListeningFormatting.defaultRecapYear()
    let refresh: @MainActor () async -> Void
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.calendar) private var calendar
    @State private var showsAllSongs = false
    @MainActor private static let relativeTime: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .numeric
        formatter.locale = .autoupdatingCurrent
        return formatter
    }()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.horizontal, pageMargin)
                    if isUnavailable {
                        ListeningMessage(
                            title: String(localized: "Listening stats aren't available"),
                            detail: String(localized: "Your server doesn't share listening stats yet.")
                        )
                    } else {
                        ListeningChips(
                            options: ListeningPeriod.allCases, selection: $period, title: ListeningFormatting.title
                        )
                        .padding(.top, 14)
                        PlaceholderReveal(isPlaceholder: stats == nil && isLoading, alignment: .leading) {
                            if let stats {
                                if stats.isEmpty {
                                    ListeningMessage(
                                        title: emptyTitle,
                                        detail: String(localized: "Play some music and it'll show up here.")
                                    )
                                    .revealSlot(0)
                                } else {
                                    sections(stats)
                                }
                                if hasError, !isStale {
                                    ForYouSectionMessage(
                                        title: String(localized: "Couldn't update your listening"),
                                        detail: String(localized: "Check your connection and try again."),
                                        retry: refresh
                                    )
                                    .padding(.horizontal, pageMargin)
                                    .padding(.top, 20)
                                }
                            } else if hasError {
                                ForYouSectionMessage(
                                    title: String(localized: "Couldn't load your listening"),
                                    detail: String(localized: "Check your connection and try again."), retry: refresh
                                )
                                .padding(.horizontal, pageMargin)
                                .padding(.top, 18)
                                .revealSlot(0)
                            }
                        } placeholder: {
                            ListeningSkeleton()
                                .padding(.horizontal, pageMargin)
                                .padding(.top, 18)
                        }
                        .opacity(isStale ? 0.45 : 1)
                        .allowsHitTesting(!isStale)
                        .accessibilityHidden(isStale)
                        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isStale)
                    }
                    if showsHistory, isUnavailable || stats == nil || stats?.isEmpty == true {
                        recentSection
                            .padding(.top, 28)
                    }
                }
                .padding(.top, 2)
                .padding(.bottom, 24)
                .phoneLandscapeReadingWidth()
            }
            #if DEBUG
            // `-SongbirdDebugListeningIDs` also scrolls to Top artists once they're in, for a screenshot of them.
            .task(id: stats?.topArtists.count ?? 0) {
                guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugListeningIDs"),
                    stats?.topArtists.isEmpty == false
                else { return }
                try? await Task.sleep(for: .milliseconds(600))
                proxy.scrollTo(Self.topArtistsID, anchor: .top)
            }
            #endif
        }
        .refreshesItself { await refresh() }
        .listeningPageBackground()
        .navigationTitle("Your listening")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    private static let topArtistsID = "listening-top-artists"

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Your listening")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var subtitle: String {
        if period == .all, let first = stats?.firstPlayAt {
            return String(
                localized: "Since \(ListeningFormatting.date(first))", comment: "All-time listening stats start date.")
        }
        return ListeningFormatting.phrase(period)
    }

    private var emptyTitle: String {
        switch period {
        case .week: String(localized: "No plays in the last 7 days")
        case .month: String(localized: "No plays in the last 30 days")
        case .year: String(localized: "No plays this year yet")
        case .all: String(localized: "Nothing played yet")
        }
    }

    @ViewBuilder
    private func sections(_ stats: ListeningStats) -> some View {
        ListeningTileGrid(tiles: Self.tiles(stats))
            .padding(.horizontal, pageMargin)
            .padding(.top, 18)
            .revealSlot(0)
        if let note = Self.countingNote(stats) {
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, pageMargin)
                .padding(.top, 10)
                .revealSlot(1)
        }
        if stats.timeline.count > 1 {
            chartCard(title: Self.timelineTitle(stats.timelineUnit)) {
                ListeningTimelineChart(buckets: stats.timeline, unit: stats.timelineUnit)
            }
            .padding(.top, 24)
            .revealSlot(2)
        }
        let highlights = Self.highlightTiles(stats)
        if !highlights.isEmpty {
            ListeningTileGrid(tiles: highlights)
                .padding(.horizontal, pageMargin)
                .padding(.top, 12)
                .revealSlot(3)
        }
        if !stats.topSongs.isEmpty {
            topSongs(stats.topSongs)
                .padding(.top, 28)
                .revealSlot(4)
        }
        if !stats.topArtists.isEmpty {
            artistShelf(String(localized: "Top artists"), artists: stats.topArtists)
                .padding(.top, 28)
                .revealSlot(5)
                .id(Self.topArtistsID)
            #if DEBUG
            // `-SongbirdDebugListeningIDs`: the id each top artist opens by ("none" draws a card that can't be
            // tapped), for a screenshot of what the server sent.
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugListeningIDs") {
                Text(verbatim: stats.topArtists.map { "\($0.name): \($0.id ?? "none")" }.joined(separator: "\n"))
                    .font(.caption2.monospaced())
                    .padding(.horizontal, pageMargin)
            }
            #endif
        }
        if !stats.topAlbums.isEmpty {
            topAlbums(stats.topAlbums)
                .padding(.top, 28)
                .revealSlot(6)
        }
        if showsHistory {
            recentSection
                .padding(.top, 28)
        }
        if let peak = stats.peakHour {
            chartCard(
                title: String(localized: "When you listen"),
                detail: String(
                    localized:
                        "Most often \(ListeningFormatting.partOfDay(peak)), around \(ListeningFormatting.hour(peak))")
            ) {
                ListeningHourChart(hours: stats.byHour)
            }
            .padding(.top, 28)
            .revealSlot(7)
        }
        if !stats.topGenres.isEmpty {
            ListeningGenreList(genres: stats.topGenres)
                .padding(.horizontal, pageMargin)
                .padding(.top, 28)
                .revealSlot(8)
        }
        if !stats.newArtists.isEmpty {
            artistShelf(
                String(localized: "New artists"),
                detail: String(
                    localized:
                        "\(ListeningFormatting.artists(stats.newArtistCount ?? stats.newArtists.count)) you hadn't played before"
                ),
                artists: stats.newArtists, ranked: false
            )
            .padding(.top, 28)
            .revealSlot(9)
        }
        moreLinks
            .padding(.horizontal, pageMargin)
            .padding(.top, 32)
            .revealSlot(10)
    }

    private func chartCard<Content: View>(
        title: String, detail: String? = nil, @ViewBuilder chart: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            chart()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listeningCard()
        .padding(.horizontal, pageMargin)
    }

    private func topSongs(_ songs: [ListeningStats.Song]) -> some View {
        // Two columns of three on a wide page.
        let few = widePage == nil ? 5 : 6
        let shown = showsAllSongs ? songs : Array(songs.prefix(few))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ListeningSectionTitle(title: String(localized: "Top songs"))
                if songs.count > few {
                    ListeningShowAllButton(total: songs.count, showsAll: $showsAllSongs)
                        .padding(.vertical, -8)
                }
            }
            .padding(.horizontal, pageMargin)
            rows(shown) { index, song in
                ListeningItemLink(value: ListeningLinks.song(song)) {
                    ListeningSongRow(
                        rank: index + 1,
                        track: PlayableTrack(
                            id: song.id ?? "", title: song.title, artist: song.artist ?? "",
                            artistId: song.artistId,
                            album: song.album, albumId: song.albumId, artworkURL: song.artworkURL
                        ),
                        trailing: ListeningFormatting.plays(song.playCount)
                    )
                }
                .transition(.opacity)
            }
        }
    }

    /// The page's songs: under each other on a phone, in two columns on a wide page. The same song can be in a list
    /// more than once, so a row is known by its place.
    @ViewBuilder
    private func rows<Item, Row: View>(
        _ items: [Item], @ViewBuilder row: @escaping (Int, Item) -> Row
    ) -> some View {
        if widePage == nil {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { row($0.offset, $0.element) }
            }
            .padding(.horizontal, pageMargin)
        } else {
            SongColumns(items: Array(items.enumerated()), id: \.offset) { row($0, $1.element) }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ListeningSectionTitle(title: String(localized: "Recent plays"))
                .padding(.horizontal, pageMargin)
            if let recentPlays {
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    rows(Self.withoutRepeats(recentPlays)) { _, listen in
                        if let track = listen.playableTrack {
                            Button {
                                play(track)
                            } label: {
                                recentRow(listen, now: timeline.date)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                String(localized: "Play \(MediaTitleFormatting.song(listen.title))"))
                        } else {
                            recentRow(listen, now: timeline.date)
                                .opacity(0.6)
                        }
                    }
                }
                if recentPlays.isEmpty {
                    Text("Nothing played yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, pageMargin)
                }
            } else if !historyFailed {
                LoadingDots()
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .accessibilityLabel("Loading recent plays")
            }
            if historyFailed {
                ForYouSectionMessage(
                    title: String(localized: "Couldn't load recent plays"),
                    detail: String(localized: "Check your connection and try again."), retry: refresh
                )
                .padding(.horizontal, pageMargin)
            }
        }
    }

    /// A song started again and again is one row, as on Recently played.
    private static func withoutRepeats(_ plays: [AllstarrPlay]) -> [AllstarrPlay] {
        var kept: [AllstarrPlay] = []
        for play in plays.prefix(20)
        where kept.last.map({ $0.itemId != play.itemId || $0.title != play.title }) ?? true {
            kept.append(play)
        }
        return kept
    }

    private func recentRow(_ listen: AllstarrPlay, now: Date) -> some View {
        ListeningSongRow(
            rank: nil,
            track: listen.playableTrack
                ?? PlayableTrack(
                    id: listen.itemId ?? "", title: listen.title, artist: listen.artist, artistId: listen.artistId,
                    album: listen.album, albumId: listen.albumId, artworkURL: listen.artworkURL
                ),
            trailing: Self.relativeTime.localizedString(for: listen.playedAt, relativeTo: now)
        )
    }

    /// Top artists are ranked cards; new artists have no order, so they keep the plain round photos.
    private func artistShelf(
        _ title: String, detail: String? = nil, artists: [ListeningStats.Artist], ranked: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ListeningSectionTitle(title: title, detail: detail)
                .padding(.horizontal, pageMargin)
            ListeningCarousel(items: artists) { index, artist in
                ListeningItemLink(value: ListeningLinks.artist(artist)) {
                    if ranked {
                        ListeningRankedArtistCard(
                            rank: index + 1, name: MediaTitleFormatting.artist(artist.name),
                            playCount: artist.playCount, artworkURL: artist.artworkURL
                        )
                    } else {
                        ListeningCoverCard(
                            title: MediaTitleFormatting.artist(artist.name),
                            subtitle: ListeningFormatting.plays(artist.playCount),
                            artworkURL: artist.artworkURL, isArtist: true
                        )
                    }
                }
            }
        }
    }

    private func topAlbums(_ albums: [ListeningStats.Album]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ListeningSectionTitle(title: String(localized: "Top albums"))
                .padding(.horizontal, pageMargin)
            ListeningCarousel(items: albums) { index, album in
                ListeningItemLink(value: ListeningLinks.album(album)) {
                    ListeningCoverCard(
                        title: MediaTitleFormatting.album(album.title),
                        subtitle: [
                            album.artist.map { MediaTitleFormatting.artist($0) },
                            ListeningFormatting.plays(album.playCount),
                        ]
                        .compactMap { $0 }.joined(separator: " · "),
                        artworkURL: album.artworkURL, rank: index + 1
                    )
                }
            }
        }
    }

    private var moreLinks: some View {
        let isThisYear = recapYear == calendar.component(.year, from: .now)
        return VStack(spacing: 12) {
            ListeningPageLink(page: .recap(year: recapYear)) {
                ListeningLinkCard(
                    title: String(localized: "Your \(String(recapYear)) Recap"),
                    detail: isThisYear
                        ? String(localized: "Your year so far, told as a story")
                        : String(localized: "Your year in music, told as a story"),
                    symbol: "calendar"
                )
            }
            .accessibilityHint("Opens your Recap")
            if showsTaste {
                ListeningPageLink(page: .taste) {
                    ListeningLinkCard(
                        title: String(localized: "Your taste"),
                        detail: String(localized: "What you play lately and usually, and how it sounds"),
                        symbol: "waveform"
                    )
                }
                .accessibilityHint("Opens your taste")
            }
        }
    }

    static func tiles(_ stats: ListeningStats) -> [ListeningTile] {
        var tiles = [
            ListeningTile(
                id: "plays", title: String(localized: "Plays"), value: ListeningFormatting.count(stats.playCount),
                symbol: "play.fill"
            )
        ]
        if let time = stats.estimatedTime, time > 0 {
            tiles.append(
                ListeningTile(
                    id: "time", title: String(localized: "Listening time"), value: ListeningFormatting.time(time),
                    symbol: "clock.fill"
                ))
        }
        if let days = stats.activeDays {
            tiles.append(
                ListeningTile(
                    id: "days", title: String(localized: "Active days"), value: ListeningFormatting.count(days),
                    symbol: "calendar"
                ))
        }
        if let songs = stats.uniqueSongs {
            tiles.append(
                ListeningTile(
                    id: "songs", title: String(localized: "Songs"), value: ListeningFormatting.count(songs),
                    symbol: "music.note"
                ))
        }
        if let artists = stats.uniqueArtists {
            tiles.append(
                ListeningTile(
                    id: "artists", title: String(localized: "Artists"), value: ListeningFormatting.count(artists),
                    symbol: "person.fill"
                ))
        }
        if stats.period != .all, let new = stats.newArtistCount, new > 0 {
            tiles.append(
                ListeningTile(
                    id: "new-artists", title: String(localized: "New artists"), value: ListeningFormatting.count(new),
                    symbol: "sparkles"
                ))
        }
        return tiles
    }

    static func highlightTiles(_ stats: ListeningStats) -> [ListeningTile] {
        var tiles: [ListeningTile] = []
        if let day = stats.biggestDay, day.playCount > 0 {
            tiles.append(
                ListeningTile(
                    id: "biggest-day", title: String(localized: "Biggest day"),
                    value: ListeningFormatting.plays(day.playCount),
                    detail: stats.period == .all || stats.period == .year
                        ? ListeningFormatting.date(day.start) : ListeningFormatting.day(day.start),
                    symbol: "flame.fill"
                ))
        }
        if let streak = stats.longestStreakDays, streak > 0 {
            tiles.append(
                ListeningTile(
                    id: "streak", title: String(localized: "Longest streak"), value: ListeningFormatting.days(streak),
                    detail: String(localized: "Listening every day"), symbol: "bolt.fill"
                ))
        }
        return tiles
    }

    /// What the numbers leave out: plays from before allstarr counted, imported history and short plays.
    static func countingNote(_ stats: ListeningStats) -> String? {
        var lines: [String] = []
        if let since = stats.observedSince, (stats.coverage ?? 1) < 0.98 || stats.period == .all {
            lines.append(String(localized: "allstarr has counted your plays since \(ListeningFormatting.date(since))."))
        }
        if let imported = stats.importedCount, imported > 0 {
            lines.append(String(localized: "Includes \(ListeningFormatting.plays(imported)) from imported history."))
        }
        if let short = stats.shortPlayCount, short > 0 {
            lines.append(
                String(
                    localized:
                        "Songs stopped before 30 seconds don't count: \(ListeningFormatting.plays(short)) left out."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    static func timelineTitle(_ unit: ListeningStats.TimelineUnit) -> String {
        switch unit {
        case .day: String(localized: "Plays by day")
        case .week: String(localized: "Plays by week")
        case .month: String(localized: "Plays by month")
        }
    }
}

/// The listener's top genres as meters of their plays, or as a ranked list when allstarr sent no counts.
struct ListeningGenreList: View {
    let genres: [ListeningStats.Genre]
    var limit = 8
    /// On its own the list has a title and a card; inside a Recap card it has neither.
    var showsTitle = true

    var body: some View {
        let shown = Array(genres.prefix(limit))
        let top = shown.compactMap(\.playCount).max() ?? 0
        VStack(alignment: .leading, spacing: 12) {
            if showsTitle {
                ListeningSectionTitle(title: String(localized: "Top genres"))
            }
            rows(shown, top: top)
                .padding(showsTitle ? 14 : 0)
                .listeningCard(isShown: showsTitle)
        }
    }

    private func rows(_ shown: [ListeningStats.Genre], top: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, genre in
                if let count = genre.playCount, top > 0 {
                    ListeningMeterRow(
                        name: ListeningFormatting.tagName(genre.name), fraction: Double(count) / Double(top),
                        value: ListeningFormatting.plays(count)
                    )
                } else {
                    HStack(spacing: 12) {
                        Text((index + 1).formatted())
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(ListeningFormatting.tagName(genre.name))
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        String(localized: "Number \(index + 1), \(ListeningFormatting.tagName(genre.name))"))
                }
            }
        }
    }
}

#Preview("Your listening · Recent plays") {
    NavigationStack {
        ListeningStatsContent(
            period: .constant(.month), stats: nil, showsHistory: true,
            recentPlays: [
                AllstarrPlay(
                    itemId: "harbor-lights", title: "Harbor Lights", artist: "The Tidelines",
                    playedAt: .now.addingTimeInterval(-7_200)
                ),
                AllstarrPlay(
                    itemId: nil, title: "Paper Lanterns", artist: "The Lantern Choir",
                    playedAt: .now.addingTimeInterval(-10_800)
                ),
            ], refresh: {}
        )
    }
}
