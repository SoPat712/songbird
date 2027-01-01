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
    /// Songs that lyrics services found for the line, ranked in with the library's own.
    var services = ServiceLyricGroup()
    /// The server's mark for the library's own songs; nil on plain Jellyfin, where rows have no marks.
    var libraryProvider: AllstarrProvider?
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
    /// The loose matches, once asked for.
    @State private var showsAllLibraryHits = false
    /// The song on the card for this line, kept while more answers come in.
    @State private var cardID: String?
    /// The services have been asked for more than 0.6 s; a quicker answer shows no progress line at all.
    @State private var servicesAreSlow = false

    @Environment(\.pageMargin) private var pageMargin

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
                .padding(.horizontal, pageMargin)
                .accessibilityLabel("Searching lyrics")
        }
        // New matches settle in place of the old ones instead of replacing them at once.
        .animation(reduceMotion ? nil : SongbirdMotion.small, value: hits.map(\.id))
        .animation(reduceMotion ? nil : SongbirdMotion.small, value: services.hits.map(\.id))
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoading)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: services.isSearching)
        .onChange(of: listing.card?.id) { _, id in
            if cardID == nil, let id { cardID = id }
        }
        .task(id: services.isSearching) {
            guard services.isSearching else {
                servicesAreSlow = false
                return
            }
            guard (try? await Task.sleep(for: .milliseconds(600))) != nil, !Task.isCancelled else { return }
            servicesAreSlow = true
        }
        .onChange(of: query) {
            playRequestID = UUID()
            cardID = nil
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

    private var listing: LyricSearchLine.MergedListing {
        LyricSearchLine.merged(
            hits, services: services.hits, for: query, showsAll: showsAllLibraryHits,
            hasOtherMatches: !services.hits.isEmpty || services.isSearching, keepingCard: cardID
        )
    }

    /// One list, best match first, whoever found it (`LyricSearchLine.merged`). While the services are asked the
    /// list ends in one line that says so, and their songs come in from there; the loose matches wait under one
    /// "Show more" at the end once everything has answered. Two groups put the library's songs over better
    /// matches from the services, and their placeholder rows jumped about as the answers came.
    @ViewBuilder
    private var matches: some View {
        let listing = listing
        let slots = PlaceholderRevealTiming.standard.slots(for: Array(listing.rows.prefix(12).map(\.id)))
        if let card = listing.card { entryCard(card) }
        LazyVStack(spacing: 0) {
            ForEach(listing.rows) { entry in
                row(entry)
                    .revealSlot(slots[entry.id])
                    .transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .songRowEnd()
        .songListMargins()

        if !hasError, !(isLoading && hits.isEmpty) {
            if services.isSearching {
                if listing.card == nil && listing.rows.isEmpty {
                    ShimmerSkeleton(count: 2, showsTitle: false)
                        .padding(.horizontal, pageMargin)
                        .accessibilityLabel("Searching your services")
                        .transition(.opacity)
                } else if servicesAreSlow {
                    HStack(spacing: 8) {
                        LoadingDots(size: .small, color: .secondary).accessibilityHidden(true)
                        Text("Searching your services…")
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, pageMargin)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .transition(.opacity)
                }
            } else {
                if listing.hidden > 0 {
                    Button {
                        showsAllLibraryHits = true
                    } label: {
                        Text("Show \(listing.hidden) more")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SongbirdColor.accent)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, pageMargin)
                    .transition(.opacity)
                }
                if let note = LyricSearchServiceSection.note(unavailable: services.unavailable) {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, pageMargin)
                        .padding(.top, 10)
                        .transition(.opacity)
                }
            }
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
                    systemImage: "quote.bubble")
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
    private func entryCard(_ entry: LyricSearchEntry) -> some View {
        switch entry {
        case .match(let best):
            card(best)
        case .service(let hit):
            if let lookup = LyricSearchLine.lookupHit(for: hit) {
                LyricSearchBestMatch(
                    hit: hitWithStart(lookup),
                    artworkURL: hit.cover,
                    isPreparingPlayback: services.playingID == hit.id
                        || (preparingServiceID ?? awaitedServiceID) == hit.id,
                    play: { playServiceHit(hit, fromLine: $0) }
                )
                .songSwipes(lookup.libraryTrack(artworkURL: hit.track?.artworkURL ?? hit.artworkURL))
                .padding(.horizontal, pageMargin)
                .padding(.top, 6)
                .padding(.bottom, 4)
                .revealSlot(0)
                .task(id: hit) { await resolveServiceHit(hit) }
            }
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
        .padding(.horizontal, pageMargin)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .revealSlot(0)
        .task(id: best) { _ = await resolveHit(best) }
    }

    @ViewBuilder
    private func row(_ entry: LyricSearchEntry) -> some View {
        switch entry {
        case .match(let hit):
            LyricSearchRow(
                hit: hitWithStart(hit), artworkURL: artworkURLs[hit.id],
                hasResolvedLine: resolvedHits.contains(hit),
                mark: hit.isExternal ? nil : libraryProvider,
                play: { playHit(hit, fromLine: $0) }
            )
            .disabled(playingID == hit.id)
            .task(id: LineLookupRequest(hit: hit, source: source)) { _ = await resolveHit(hit) }
        case .service(let hit):
            let lookup = LyricSearchLine.lookupHit(for: hit)
            ServiceLyricRow(
                hit: hit, lineStart: lookup.flatMap { lineStarts[$0] },
                hasResolvedLine: lookup.map { resolvedHits.contains($0) } ?? true,
                play: { playServiceHit(hit, fromLine: $0) }, find: { services.find(hit) }
            )
            .disabled(services.playingID == hit.id || (preparingServiceID ?? awaitedServiceID) == hit.id)
            .task(id: hit) { await resolveServiceHit(hit) }
        }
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
                        .foregroundStyle(foreground.dimmed(0.6))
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
                                    .foregroundStyle(foreground.dimmed(0.7))
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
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
                String(localized: "From This Line"), systemImage: "quote.bubble", isMain: true, foreground: foreground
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
            .frame(minHeight: 44)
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
    /// Where the song plays from, before the artist, as a service's match has it: the rows share one list.
    var mark: AllstarrProvider? = nil
    /// The version of the song that the row plays, where the search found a better one than the match itself.
    var version: LibraryTrack? = nil
    let play: @MainActor (Bool) -> Void
    @Environment(\.pageMargin) private var pageMargin
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    /// A tap plays from the matched line when the server says where it is sung, and from the start when it doesn't.
    private var playsFromLine: Bool { hit.startMs != nil }
    private var song: LibraryTrack { version ?? hit.libraryTrack(artworkURL: artworkURL) }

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
                .reachesIntoMargin()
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
        .modifier(LovedSongMark(song: song, gutterWidth: pageMargin))
        // A song found by its lyrics swipes like every song row: Add to Queue and the rest.
        .songSwipes(song, gutter: pageMargin)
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
                HStack(spacing: 5) {
                    if let mark, mark.iconURL != nil || mark.glyphURL != nil {
                        SongProviderIcon(provider: mark, size: 14)
                            .accessibilityHidden(true)
                    }
                    Text(MediaTitleFormatting.artist(hit.artist))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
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

    /// Between two lines of a song that are quoted in one row, as in print.
    static let lineBreak = " / "

    static func quote(
        _ hit: LyricSearchHit, font: Font, highlightForeground: Color
    ) -> AttributedString {
        let before = hit.before.flatMap { $0.isEmpty ? nil : $0 }
        let after = hit.after.flatMap { $0.isEmpty ? nil : $0 }
        let prefix = "“" + (before.map { $0 + lineBreak } ?? "")
        let text = prefix + hit.text + (after.map { lineBreak + $0 } ?? "") + "”"
        var result = AttributedString(text)
        func light(_ highlights: [NSRange], in line: String, at start: Int) {
            let lineLength = line.utf16.count
            for highlight in highlights {
                guard highlight.location >= 0, highlight.length > 0,
                    highlight.location <= lineLength, highlight.length <= lineLength - highlight.location,
                    let range = Range(
                        NSRange(location: start + highlight.location, length: highlight.length), in: text),
                    let lower = AttributedString.Index(range.lowerBound, within: result),
                    let upper = AttributedString.Index(range.upperBound, within: result)
                else { continue }
                result[lower..<upper].font = font
                result[lower..<upper].foregroundColor = highlightForeground
            }
        }
        if let before { light(hit.highlightsBefore, in: before, at: 1) }
        light(hit.highlights, in: hit.text, at: prefix.utf16.count)
        if let after { light(hit.highlightsAfter, in: after, at: (prefix + hit.text + lineBreak).utf16.count) }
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
