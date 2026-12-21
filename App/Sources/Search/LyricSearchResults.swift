import DesignSystem
import LyricsKit
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct LyricSearchResults: View {
    let query: String
    let hits: [LyricSearchHit]
    let artworkURLs: [String: URL]
    let isLoading: Bool
    let hasError: Bool
    let playingID: String?
    let play: @MainActor (LyricSearchHit, Bool) -> Void
    let retry: @MainActor () -> Void
    /// Songs that lyrics services found for the line, shown as a second group under the library's own.
    var services = ServiceLyricGroup()
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(LyricsPrefetcher.self) private var lyricsPrefetcher: LyricsPrefetcher?
    @Environment(ItemFactsStore.self) private var itemFacts: ItemFactsStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playRequestID = UUID()
    @State private var lineLookups: [LyricSearchHit: Task<Int64?, Never>] = [:]
    @State private var lineStarts: [LyricSearchHit: Int64] = [:]
    @State private var resolvedHits: Set<LyricSearchHit> = []
    /// A service's match whose line is being looked up after "From This Line" was chosen.
    @State private var preparingServiceID: String?
    /// A service's match tapped while what it plays was still being looked for; it plays once that is known.
    @State private var awaitedServiceID: String?
    /// The library's matches past the first few, once asked for.
    @State private var showsAllLibraryHits = false

    private var source: ItemFactsConnectionID {
        ItemFactsConnectionID(
            accountId: accounts?.currentAccountId, connection: accounts?.currentConnection,
            capabilities: accounts?.currentCapabilities
        )
    }

    var body: some View {
        // Matches for the line as it was a moment ago, while the line as it is now is searched.
        let isStale = isLoading && !hits.isEmpty
        PlaceholderReveal(isPlaceholder: isLoading && hits.isEmpty, spacing: 14) {
            LazyVStack(spacing: 0) { matches }
                // They stay where they are and dim, after a moment so a quick answer doesn't flicker.
                .opacity(isStale ? 0.5 : 1)
                .allowsHitTesting(!isStale)
                .animation(reduceMotion ? nil : SongbirdMotion.quick.delay(isStale ? 0.35 : 0), value: isStale)
        } placeholder: {
            ShimmerSkeleton(count: 4)
                .padding(.horizontal, SongbirdSpacing.page)
                .accessibilityLabel("Searching lyrics")
        }
        // New matches settle in place of the old ones instead of replacing them at once.
        .animation(reduceMotion ? nil : SongbirdMotion.small, value: hits.map(\.id))
        .animation(reduceMotion ? nil : SongbirdMotion.small, value: services.hits.map(\.id))
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoading)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: services.isSearching)
        .onChange(of: query) {
            playRequestID = UUID()
            showsAllLibraryHits = false
            awaitedServiceID = nil
        }
        .onChange(of: services.hits) { playAwaitedServiceHit() }
        .onChange(of: hits) { playRequestID = UUID() }
        #if DEBUG
        .task(id: hits.map(\.id)) { await traceHits() }
        #endif
        .onChange(of: source) {
            playRequestID = UUID()
            for lookup in lineLookups.values { lookup.cancel() }
            lineLookups = [:]
            lineStarts = [:]
            resolvedHits = []
        }
        .onDisappear { playRequestID = UUID() }
    }

    @ViewBuilder
    private var matches: some View {
        // The large card is for a line that is really there. The library's search also returns loose matches, and
        // a loose one as the "best match" looked wrong.
        let listing = LyricSearchLine.listing(
            hits, for: query, showsAll: showsAllLibraryHits,
            hasOtherMatches: !self.services.hits.isEmpty || self.services.isSearching
        )
        // A service's match is left out only where the same song shows above it: one held back under "Show all"
        // must not take the song off the screen altogether.
        let services = shownServices(beside: listing)
        // While the first answer is still on its way the page's placeholder stands for everything: the services'
        // own heading and placeholder rows drew on top of it.
        let showsServices =
            !hasError && !(isLoading && hits.isEmpty)
            && (services.isShown || !listing.stored.isEmpty || listing.card?.isExternal == true)
        let showsLibrary = listing.cardIsLibrary || !listing.library.isEmpty || listing.hidden > 0

        // The group that holds the best match comes first.
        if listing.card?.isExternal == true {
            if showsServices { servicesGroup(listing, services: services) }
            if showsLibrary { libraryGroup(listing, showsHeader: true) }
        } else {
            // With two groups on screen each one says where its songs come from.
            if showsLibrary {
                libraryGroup(listing, showsHeader: showsServices && (listing.cardIsLibrary || !listing.library.isEmpty))
            }
            if showsServices { servicesGroup(listing, services: services) }
        }

        if hasError {
            PageLoadError(
                title: String(localized: "Couldn't search lyrics"),
                spokenRetryLabel: String(localized: "Try searching lyrics again"), retry: { retry() }
            )
            .revealSlot(0)
            .transition(.opacity)
        } else if !isLoading && hits.isEmpty && !self.services.isShown {
            ContentUnavailableView {
                Label(
                    query.count < 2
                        ? String(localized: "Search by lyrics") : String(localized: "No lyric matches for “\(query)”"),
                    systemImage: "text.bubble")
            } description: {
                Text(
                    query.count < 2
                        ? String(localized: "Type at least two characters from a line you remember.")
                        : String(localized: "Try another line from the song."))
            }
            .revealSlot(0)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func card(_ best: LyricSearchHit) -> some View {
        LyricSearchBestMatch(
            hit: hitWithStart(best),
            artworkURL: artworkURLs[best.id],
            isPreparingPlayback: playingID == best.id,
            play: { playHit(best, fromLine: $0) }
        )
        .songSwipes(best.libraryTrack(artworkURL: artworkURLs[best.id]))
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .revealSlot(0)
        .task(id: best) { _ = await resolveHit(best) }
    }

    @ViewBuilder
    private func rows(_ shown: [LyricSearchHit]) -> some View {
        if !shown.isEmpty {
            let slots = PlaceholderRevealTiming.standard.slots(for: hits.prefix(12).map(\.id))
            LazyVStack(spacing: 0) {
                ForEach(shown) { hit in
                    LyricSearchRow(
                        hit: hitWithStart(hit), artworkURL: artworkURLs[hit.id],
                        hasResolvedLine: resolvedHits.contains(hit),
                        play: { playHit(hit, fromLine: $0) }
                    )
                    .disabled(playingID == hit.id)
                    .revealSlot(slots[hit.id])
                    .task(id: LineLookupRequest(hit: hit, source: source)) { _ = await resolveHit(hit) }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
        }
    }

    /// Songs of the listener's own library: the card when it is one of them, the strong rows, and the way to the
    /// loose ones.
    @ViewBuilder
    private func libraryGroup(_ listing: LyricSearchLine.Listing, showsHeader: Bool) -> some View {
        if showsHeader {
            LyricSearchGroupHeader(title: String(localized: "In your library"))
                .revealSlot(0)
        }
        if let best = listing.card, !best.isExternal { card(best) }
        rows(listing.library)
        if listing.hidden > 0 {
            Button {
                showsAllLibraryHits = true
            } label: {
                Text(
                    listing.hiddenLibrary > 0
                        ? String(localized: "Show all \(listing.libraryTotal) from your library")
                        : String(localized: "Show \(listing.hiddenStored) more")
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SongbirdColor.accent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .transition(.opacity)
        }
    }

    /// Songs from outside the library: those whose lyrics the server already holds, then what the lyrics services
    /// find.
    @ViewBuilder
    private func servicesGroup(_ listing: LyricSearchLine.Listing, services: ServiceLyricGroup) -> some View {
        LyricSearchGroupHeader(title: String(localized: "From your services"))
            .revealSlot(0)
        if let best = listing.card, best.isExternal { card(best) }
        rows(listing.stored)
        LyricSearchServiceSection(
            group: services, showsHeader: false,
            line: { hit in
                guard let lookup = LyricSearchLine.lookupHit(for: hit) else { return (nil, true) }
                return (lineStarts[lookup], resolvedHits.contains(lookup))
            },
            resolve: resolveServiceHit, play: playServiceHit, preparingID: preparingServiceID ?? awaitedServiceID
        )
    }

    private struct LineLookupRequest: Equatable {
        let hit: LyricSearchHit
        let source: ItemFactsConnectionID
    }

    private func playHit(_ hit: LyricSearchHit, fromLine: Bool) {
        playRequestID = UUID()
        let resolved = hitWithStart(hit)
        guard fromLine, resolved.startMs == nil else {
            play(resolved, fromLine)
            return
        }
        let request = playRequestID
        Task {
            let resolved = await resolveHit(hit)
            guard playRequestID == request else { return }
            play(resolved, resolved.startMs != nil)
        }
    }

    /// Looks for a service match's line in its song's lyrics, as the rows above do for the library's.
    private func resolveServiceHit(_ hit: ServiceLyricHit) async {
        guard let lookup = LyricSearchLine.lookupHit(for: hit) else { return }
        let resolved = await resolveHit(lookup)
        #if DEBUG
        // `-SongbirdDebugServiceLyricLine`: says on stderr where each service match's line was found and plays the
        // first one found from its line, to check "From This Line" without a tap.
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugServiceLyricLine") else { return }
        let start = resolved.startMs.map { "\($0) ms" } ?? "not found"
        FileHandle.standardError.write(Data("SERVICELINE \(hit.title) (\(lookup.itemId)): \(start)\n".utf8))
        if resolved.startMs != nil, !DebugServiceLyricLine.hasPlayed {
            DebugServiceLyricLine.hasPlayed = true
            playServiceHit(hit, fromLine: true)
        }
        #else
        _ = resolved
        #endif
    }

    private func shownServices(beside listing: LyricSearchLine.Listing) -> ServiceLyricGroup {
        var group = services
        group.hits = services.hits.excluding([listing.card].compactMap { $0 } + listing.library + listing.stored)
        return group
    }

    /// Plays the match that was tapped before its song was found, or looks it up when nothing was.
    private func playAwaitedServiceHit() {
        guard let id = awaitedServiceID else { return }
        guard let hit = services.hits.first(where: { $0.id == id }) else {
            awaitedServiceID = nil
            return
        }
        guard !hit.isMatching else { return }
        awaitedServiceID = nil
        hit.track == nil ? services.find(hit) : services.play(hit, nil)
    }

    private func playServiceHit(_ hit: ServiceLyricHit, fromLine: Bool) {
        playRequestID = UUID()
        preparingServiceID = nil
        awaitedServiceID = nil
        guard !(hit.isMatching && hit.track == nil) else {
            awaitedServiceID = hit.id
            return
        }
        guard fromLine, let lookup = LyricSearchLine.lookupHit(for: hit) else {
            services.play(hit, nil)
            return
        }
        if let start = lineStarts[lookup] {
            services.play(hit, start)
            return
        }
        let request = playRequestID
        preparingServiceID = hit.id
        Task {
            let resolved = await resolveHit(lookup)
            guard playRequestID == request else { return }
            preparingServiceID = nil
            services.play(hit, resolved.startMs)
        }
    }

    private func hitWithStart(_ hit: LyricSearchHit) -> LyricSearchHit {
        var resolved = hit
        resolved.startMs = hit.startMs ?? lineStarts[hit]
        return resolved
    }

    private func resolveHit(_ hit: LyricSearchHit) async -> LyricSearchHit {
        if hitWithStart(hit).startMs != nil { return hitWithStart(hit) }
        guard !Task.isCancelled else { return hit }
        guard LyricSearchLine.needsLookup(for: hit) else {
            resolvedHits.insert(hit)
            return hit
        }
        let lookupSource = source
        let lookup: Task<Int64?, Never>
        if let existing = lineLookups[hit] {
            lookup = existing
        } else {
            guard let accounts, let connection = accounts.currentConnection else {
                resolvedHits.insert(hit)
                return hit
            }
            let accountID = accounts.currentAccountId
            let rich = accounts.currentCapabilities?.supports(.lyricsRich) == true
            let selection = itemFacts?.lyricsSources(for: hit.itemId)?.chosen
            let prefetcher = lyricsPrefetcher
            let downloads = DownloadManager.shared
            let isOffline = downloads.accountId == accountID && downloads.isOffline
            lookup = Task {
                do {
                    try Task.checkCancellation()
                    guard source == lookupSource else { return nil }
                    let lyrics: Lyrics?
                    if let prefetcher {
                        prefetcher.use(accountId: accountID, connection: connection)
                        if isOffline {
                            lyrics =
                                prefetcher.cachedLyrics(
                                    itemId: hit.itemId, allstarrRich: rich, selection: selection
                                )?.lyrics
                        } else {
                            lyrics = try await prefetcher.lyrics(
                                itemId: hit.itemId, allstarrRich: rich, selection: selection
                            )
                        }
                    } else if !isOffline {
                        lyrics = try await connection.musicLibrary.lyrics(itemId: hit.itemId, allstarrRich: rich)
                    } else {
                        lyrics = nil
                    }
                    return LyricSearchLine.startMs(for: hit, in: lyrics)
                } catch {
                    return nil
                }
            }
            lineLookups[hit] = lookup
        }
        let start = await lookup.value
        guard !lookup.isCancelled, source == lookupSource else { return hit }
        lineStarts[hit] = start
        resolvedHits.insert(hit)
        return hitWithStart(hit)
    }
}

#if DEBUG
extension LyricSearchResults {
    /// `-SongbirdDebugLyricHitTrace`: says on stderr, for the library's first matches, where the server puts the line
    /// and where the same words stand in the lyrics Songbird shows for that song.
    fileprivate func traceHits() async {
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLyricHitTrace"),
            let accounts, let connection = accounts.currentConnection
        else { return }
        let rich = accounts.currentCapabilities?.supports(.lyricsRich) == true
        for hit in hits.prefix(6) {
            let lyrics = try? await connection.musicLibrary.lyrics(itemId: hit.itemId, allstarrRich: rich)
            var unplaced = hit
            unplaced.startMs = nil
            unplaced.synced = nil
            let placed = LyricSearchLine.startMs(for: unplaced, in: lyrics)
            let near =
                lyrics?.lines.filter { line in
                    guard let start = line.start, let placed else { return false }
                    return abs(start * 1_000 - Double(placed)) < 9_000
                }.map { "\(Int(($0.start ?? 0) * 1_000)):\($0.text.prefix(34))" }.joined(separator: " | ") ?? ""
            FileHandle.standardError.write(
                Data(
                    "LYRICHIT \(hit.title) / \(hit.artist) id=\(hit.itemId.prefix(24)) external=\(hit.isExternal) score=\(hit.score) server=\(hit.startMs.map(String.init) ?? "nil") placed=\(placed.map(String.init) ?? "nil") timing=\(lyrics.map { "\($0.timing)" } ?? "none") source=\(hit.source.id) text=\(hit.text.prefix(60)) near=[\(near)]\n"
                        .utf8
                ))
        }
    }
}

@MainActor
private enum DebugServiceLyricLine {
    static var hasPlayed = false
}
#endif

struct LyricSearchBestMatch: View {
    let hit: LyricSearchHit
    let artworkURL: URL?
    let isPreparingPlayback: Bool
    let play: @MainActor (Bool) -> Void
    var previewPalette: ArtworkPalette? = nil
    @ScaledMetric(relativeTo: .title2) private var quoteSize = 24
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    /// Both ways to play stand on the card as buttons. The card was a menu button, and iOS 26
    /// turns a menu's label into its menu: the whole card morphed into "From this line / From the start".
    var body: some View {
        SearchArtworkCard(artworkURL: artworkURL, previewPalette: previewPalette) { foreground in
            VStack(alignment: .leading, spacing: 12) {
                // The card itself plays from the line that was searched for, as its first button does.
                Button {
                    play(hit.startMs != nil)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("BEST LYRIC MATCH")
                            .font(.caption2.weight(.heavy))
                            .tracking(0.8)
                            .foregroundStyle(foreground.opacity(0.8))
                            .accessibilityAddTraits(.isHeader)
                        Text(
                            LyricSearchFormatting.quote(
                                hit, font: .system(size: quoteSize, weight: .heavy), highlightForeground: foreground
                            )
                        )
                        .font(.system(size: quoteSize, weight: .heavy))
                        .foregroundStyle(foreground.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            ArtworkImage(url: artworkURL, cornerRadius: SongbirdRadius.coverRow)
                                .frame(width: 44, height: 44)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(MediaTitleFormatting.song(hit.title))
                                    .font(.system(size: titleSize, weight: .medium))
                                Text(LyricSearchFormatting.metadata(hit))
                                    .font(.footnote)
                                    .foregroundStyle(foreground.opacity(0.7))
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    "Best lyric match, \(MediaTitleFormatting.song(hit.title)), \(LyricSearchFormatting.metadata(hit)), \(hit.text)"
                )
                .accessibilityValue(isPreparingPlayback ? String(localized: "Loading song") : "")
                .accessibilityHint(
                    hit.startMs != nil
                        ? String(localized: "Plays from this line") : String(localized: "Play from the start"))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { choices(foreground) }
                    VStack(alignment: .leading, spacing: 8) { choices(foreground) }
                }
            }
            .foregroundStyle(foreground)
        }
        .disabled(isPreparingPlayback)
    }

    @ViewBuilder private func choices(_ foreground: Color) -> some View {
        if hit.startMs != nil {
            choice(
                String(localized: "From This Line"), systemImage: "text.bubble", isMain: true, foreground: foreground
            ) { play(true) }
            .accessibilityLabel("Play \(MediaTitleFormatting.song(hit.title)) from this line")
        }
        choice(
            String(localized: "From the Start"), systemImage: "play.fill", isMain: hit.startMs == nil,
            foreground: foreground
        ) { play(false) }
        .accessibilityLabel("Play \(MediaTitleFormatting.song(hit.title)) from the start")
    }

    private func choice(
        _ title: String, systemImage: String, isMain: Bool, foreground: Color, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isMain, isPreparingPlayback {
                    LoadingDots(size: .mini, color: .black)
                        .frame(width: 16)
                } else {
                    Image(systemName: systemImage)
                        .font(.footnote.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isMain ? Color.black : foreground)
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .background(isMain ? Color.white.opacity(0.92) : foreground.opacity(0.16), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

struct LyricSearchRow: View {
    let hit: LyricSearchHit
    let artworkURL: URL?
    let hasResolvedLine: Bool
    let play: @MainActor (Bool) -> Void
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    /// A tap plays from the matched line when the server says where it is sung, and from the start when it doesn't.
    private var playsFromLine: Bool { hit.startMs != nil }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                play(playsFromLine)
            } label: {
                rowLabel
            }
            if playsFromLine {
                // The other way to play, where the row's menu used to open (the menu morphed out of the row).
                Button {
                    play(false)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(MediaTitleFormatting.song(hit.title)), \(MediaTitleFormatting.artist(hit.artist)), \(hit.text)"
        )
        .accessibilityHint(
            playsFromLine ? String(localized: "Plays from this line") : String(localized: "Play from the start")
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { play(playsFromLine) }
        .accessibilityActions {
            if hit.startMs != nil || !hasResolvedLine {
                Button("From This Line") { play(true) }
            }
            Button("From the Start") { play(false) }
        }
        .modifier(LovedSongMark(song: hit.libraryTrack(artworkURL: artworkURL), gutterWidth: 18))
        // A song found by its lyrics swipes like every song row: Add to Queue and the rest.
        .songSwipes(hit.libraryTrack(artworkURL: artworkURL), gutter: 18)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .padding(.leading, 56)
                .accessibilityHidden(true)
        }
    }

    private var rowLabel: some View {
        HStack(spacing: 12) {
            ArtworkImage(url: artworkURL, cornerRadius: SongbirdRadius.coverRow)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(MediaTitleFormatting.song(hit.title))
                    .font(.system(size: titleSize, weight: .medium))
                    .foregroundStyle(.primary)
                Text(LyricSearchFormatting.quote(hit, font: .footnote.bold(), highlightForeground: .primary))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(MediaTitleFormatting.artist(hit.artist))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 66)
        .contentShape(.rect)
    }
}

private enum LyricSearchPreviewData {
    static let hit: LyricSearchHit = {
        let text = "And the night is burning slow"
        return LyricSearchHit(
            itemId: "ember-season", title: "Ember Season", artist: "The Lantern Choir",
            album: nil, albumId: nil, isExternal: false, text: text,
            startMs: 111_000, endMs: nil, before: nil, after: nil,
            highlights: text.range(of: "burning slow").map { [NSRange($0, in: text)] } ?? [],
            score: 1, source: .init(id: "stored", name: "Stored lyrics")
        )
    }()
}

#Preview("Lyric match · Playback choices") {
    VStack(spacing: 14) {
        LyricSearchBestMatch(
            hit: LyricSearchPreviewData.hit, artworkURL: nil, isPreparingPlayback: false, play: { _ in }
        )
        LyricSearchRow(
            hit: LyricSearchPreviewData.hit, artworkURL: nil,
            hasResolvedLine: true, play: { _ in }
        )
    }
    .padding(20)
}

#Preview("Lyric match · Accessible playback choices") {
    ScrollView {
        VStack(spacing: 14) {
            LyricSearchBestMatch(
                hit: LyricSearchPreviewData.hit, artworkURL: nil, isPreparingPlayback: false, play: { _ in }
            )
            LyricSearchRow(
                hit: LyricSearchPreviewData.hit, artworkURL: nil,
                hasResolvedLine: true, play: { _ in }
            )
        }
        .padding(20)
    }
    .dynamicTypeSize(.accessibility5)
    .preferredColorScheme(.dark)
}

enum LyricSearchFormatting {
    static func metadata(_ hit: LyricSearchHit) -> String {
        guard let startMs = hit.startMs else { return MediaTitleFormatting.artist(hit.artist) }
        let seconds = max(0, startMs / 1_000)
        let time = Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
        // "at": everywhere else a time after the artist is the song's length, and "Griff · 0:30" read as a
        // thirty-second song. This one is where the line is sung.
        return String(
            localized: "\(MediaTitleFormatting.artist(hit.artist)) · at \(time)",
            comment: "A lyric match: the artist, then how far into the song the matched line is sung."
        )
    }

    static func quote(
        _ hit: LyricSearchHit, font: Font, highlightForeground: Color
    ) -> AttributedString {
        let before = hit.before.flatMap { $0.isEmpty ? nil : $0 }
        let after = hit.after.flatMap { $0.isEmpty ? nil : $0 }
        let prefix = "“" + (before.map { "\($0) " } ?? "")
        let text = prefix + hit.text + (after.map { " \($0)" } ?? "") + "”"
        var result = AttributedString(text)
        let lineLength = hit.text.utf16.count
        for highlight in hit.highlights {
            guard highlight.location >= 0, highlight.length > 0,
                highlight.location <= lineLength, highlight.length <= lineLength - highlight.location,
                let range = Range(
                    NSRange(location: prefix.utf16.count + highlight.location, length: highlight.length), in: text),
                let lower = AttributedString.Index(range.lowerBound, within: result),
                let upper = AttributedString.Index(range.upperBound, within: result)
            else { continue }
            result[lower..<upper].font = font
            result[lower..<upper].foregroundColor = highlightForeground
        }
        return result
    }
}

extension LyricSearchHit {
    /// The song a lyric match is, for the actions every song row has.
    func libraryTrack(artworkURL: URL?) -> LibraryTrack {
        LibraryTrack(
            track: PlayableTrack(
                id: itemId, title: title, artist: artist, album: album, albumId: albumId, artworkURL: artworkURL))
    }
}
