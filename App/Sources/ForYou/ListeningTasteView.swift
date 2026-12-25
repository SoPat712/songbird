import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// "Your taste": what the listener has played lately next to what they usually play, then how the songs
/// they finish sound next to their library.
struct ListeningTastePage: View {
    var context = ListeningContext.browse
    @Environment(AccountManager.self) private var accounts
    @State private var model = ListeningModel()

    var body: some View {
        let source = currentSource
        let connection = accounts.currentMusicConnection?.jellyfin.flatMap { $0.isAllstarr ? $0 : nil }
        let isCurrent = model.source == source
        ListeningTasteContent(
            taste: isCurrent ? model.taste : nil,
            sound: isCurrent ? model.sound : nil,
            isLoading: !isCurrent || model.isLoadingTaste,
            tasteFailed: isCurrent && model.tasteFailed,
            soundFailed: isCurrent && model.soundFailed,
            isUnavailable: !source.supportsTaste
                || (isCurrent && model.tasteUnavailable && model.taste == nil && model.sound == nil),
            refresh: {
                guard source == currentSource else { return }
                await model.loadTaste()
            }
        )
        .environment(\.listeningContext, context)
        .environment(\.listeningSource, source.home)
        .task(id: source) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled, source == currentSource else { return }
            model.use(connection: connection, source: source)
            await model.loadTaste()
        }
    }

    private var currentSource: ForYouSourceID {
        accounts.currentForYouSource
    }
}

/// Lately or usually: the two layers of the listener's taste.
enum ListeningTasteLayer: Hashable, CaseIterable {
    case lately, usually

    var title: String {
        switch self {
        case .lately: String(localized: "Lately", comment: "The recent layer of the listener's taste.")
        case .usually: String(localized: "Usually", comment: "The long-run layer of the listener's taste.")
        }
    }
}

struct ListeningTasteContent: View {
    let taste: ListeningTaste?
    let sound: ListeningSound?
    var isLoading = false
    var tasteFailed = false
    var soundFailed = false
    var isUnavailable = false
    let refresh: @MainActor () async -> Void
    @State private var layer = ListeningTasteLayer.lately
    @State private var showsAllTags = false
    @State private var showsAllArtists = false
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, pageMargin)
                if isUnavailable {
                    ListeningMessage(
                        title: String(localized: "Your taste isn't available"),
                        detail: String(localized: "Your server doesn't share a taste profile yet."), symbol: "waveform"
                    )
                } else {
                    PlaceholderReveal(isPlaceholder: taste == nil && sound == nil && isLoading, alignment: .leading) {
                        tasteSections
                        soundSection
                    } placeholder: {
                        skeleton
                    }
                }
            }
            .padding(.top, 2)
            .padding(.bottom, 32)
            .phoneLandscapeReadingWidth()
        }
        .refreshesItself { await refresh() }
        .listeningPageBackground()
        .navigationTitle("Your taste")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Your taste")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("What your listening says you like")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Taste

    /// The tags and the artists stand beside each other on a wide page: a bar as long as the page says no more.
    private var usesColumns: Bool { widePage != nil && !dynamicTypeSize.isAccessibilitySize }

    @ViewBuilder
    private var tasteSections: some View {
        if let taste {
            if taste.isPaused || taste.usesImportedHistory != nil {
                notes(taste)
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 14)
                    .revealSlot(0)
            }
            if taste.isEmpty {
                ListeningMessage(
                    title: String(localized: "Your taste is still taking shape"),
                    detail: String(localized: "Keep listening and allstarr will learn what you like."),
                    symbol: "sparkles"
                )
                .revealSlot(1)
            } else {
                let shown = layer == .lately ? taste.lately : taste.usually
                let other = layer == .lately ? taste.usually : taste.lately
                ListeningChips(options: ListeningTasteLayer.allCases, selection: $layer, title: { $0.title })
                    .padding(.top, 16)
                    .revealSlot(1)
                Text(explanation(taste))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 6)
                    .revealSlot(1)
                if shown.isEmpty {
                    Text(
                        layer == .lately
                            ? String(localized: "Nothing stands out from your recent listening yet.")
                            : String(localized: "Nothing stands out from your listening over time yet.")
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 20)
                }
                if usesColumns, !shown.tags.isEmpty, !shown.artists.isEmpty {
                    PairedCards(spacing: pageMargin) {
                        tags(shown.tags, other: other.tags)
                            .revealSlot(2)
                        artists(shown.artists, other: other.artists)
                            .revealSlot(3)
                    }
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 20)
                } else {
                    if !shown.tags.isEmpty {
                        tags(shown.tags, other: other.tags)
                            .padding(.horizontal, pageMargin)
                            .padding(.top, 20)
                            .revealSlot(2)
                    }
                    if !shown.artists.isEmpty {
                        artists(shown.artists, other: other.artists)
                            .padding(.horizontal, pageMargin)
                            .padding(.top, 28)
                            .revealSlot(3)
                    }
                }
                if !taste.nudges.isEmpty {
                    nudges(taste.nudges)
                        .padding(.top, 28)
                        .revealSlot(4)
                }
            }
            if tasteFailed {
                ForYouSectionMessage(
                    title: String(localized: "Couldn't update your taste"),
                    detail: String(localized: "Check your connection and try again."), retry: refresh
                )
                .padding(.horizontal, pageMargin)
                .padding(.top, 20)
            }
        } else if tasteFailed {
            ForYouSectionMessage(
                title: String(localized: "Couldn't load your taste"),
                detail: String(localized: "Check your connection and try again."), retry: refresh
            )
            .padding(.horizontal, pageMargin)
            .padding(.top, 18)
            .revealSlot(0)
        }
    }

    private func explanation(_ taste: ListeningTaste) -> String {
        switch layer {
        case .lately:
            let lead = String(localized: "What you've been playing recently.")
            guard let weight = taste.latelyWeight else { return lead }
            return lead + " "
                + String(localized: "Lately counts for \(ListeningFormatting.percent(weight)) of your taste.")
        case .usually:
            return String(localized: "What you play over the long run.")
        }
    }

    private func notes(_ taste: ListeningTaste) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if taste.isPaused {
                Label(
                    String(localized: "Learning is paused, so new plays don't change your taste."),
                    systemImage: "pause.circle.fill"
                )
            }
            if let imported = taste.usesImportedHistory {
                Label(
                    imported
                        ? String(localized: "Includes your imported listening history.")
                        : String(localized: "Leaves out your imported listening history."),
                    systemImage: "clock.arrow.circlepath"
                )
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tags(_ tags: [ListeningTaste.Strength], other: [ListeningTaste.Strength]) -> some View {
        let otherNames = Set(other.map { $0.name.lowercased() })
        let shown = showsAllTags ? tags : Array(tags.prefix(8))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ListeningSectionTitle(title: String(localized: "Tags"))
                if tags.count > 8 {
                    ListeningShowAllButton(total: tags.count, showsAll: $showsAllTags)
                        .padding(.vertical, -8)
                }
            }
            VStack(spacing: 4) {
                // Keyed by name, so a fresh order moves rows instead of swapping their contents.
                ForEach(shown, id: \.name) { tag in
                    ListeningMeterRow(
                        name: ListeningFormatting.tagName(tag.name), fraction: tag.strength / 100,
                        value: Int(tag.strength.rounded()).formatted(),
                        accessibilityValue: String(localized: "Strength \(Int(tag.strength.rounded())) out of 100"),
                        badge: badge(for: tag, otherNames: otherNames)
                    )
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: shown.map(\.name))
            .padding(14)
            .frame(maxHeight: usesColumns ? .infinity : nil, alignment: .top)
            .listeningCard()
        }
    }

    private func artists(_ artists: [ListeningTaste.Strength], other: [ListeningTaste.Strength]) -> some View {
        let otherNames = Set(other.map { $0.name.lowercased() })
        let shown = showsAllArtists ? artists : Array(artists.prefix(8))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ListeningSectionTitle(title: String(localized: "Artists"))
                if artists.count > 8 {
                    ListeningShowAllButton(total: artists.count, showsAll: $showsAllArtists)
                        .padding(.vertical, -8)
                }
            }
            VStack(spacing: 4) {
                ForEach(shown, id: \.name) { artist in
                    ListeningItemLink(value: ListeningLinks.artist(artist)) {
                        HStack(spacing: 12) {
                            ListeningArtwork(name: artist.name, url: artist.artworkURL, isArtist: true, size: 40)
                            ListeningMeterRow(
                                name: MediaTitleFormatting.artist(artist.name), fraction: artist.strength / 100,
                                value: Int(artist.strength.rounded()).formatted(),
                                accessibilityValue: String(
                                    localized: "Strength \(Int(artist.strength.rounded())) out of 100"),
                                badge: badge(for: artist, otherNames: otherNames)
                            )
                        }
                        .contentShape(.rect)
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: shown.map(\.name))
            .padding(14)
            .frame(maxHeight: usesColumns ? .infinity : nil, alignment: .top)
            .listeningCard()
        }
    }

    /// Lately marks what's new next to the long run.
    private func badge(for item: ListeningTaste.Strength, otherNames: Set<String>) -> String? {
        guard layer == .lately, !otherNames.isEmpty, !otherNames.contains(item.name.lowercased()) else { return nil }
        return String(localized: "New", comment: "A tag or artist in recent listening but not in the long run.")
    }

    private func nudges(_ nudges: [ListeningTaste.Nudge]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ListeningSectionTitle(
                title: String(localized: "Your adjustments"),
                detail: String(localized: "What you've asked for more or less of")
            )
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(nudges.enumerated()), id: \.offset) { index, nudge in
                    if index > 0 { Divider() }
                    HStack(spacing: 12) {
                        Image(systemName: nudgeSymbol(nudge))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(nudge.direction == .less ? Color.secondary : SongbirdColor.accent)
                            .accessibilityHidden(true)
                        Text(nudgeText(nudge))
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let kind = nudge.kind {
                            Text(ListeningFormatting.tagName(kind))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 14)
            .listeningCard()
        }
        .padding(.horizontal, pageMargin)
    }

    private func nudgeText(_ nudge: ListeningTaste.Nudge) -> String {
        switch nudge.direction {
        case .more: String(localized: "More \(nudge.name)", comment: "A nudge toward more of a tag or artist.")
        case .less: String(localized: "Less \(nudge.name)", comment: "A nudge toward less of a tag or artist.")
        case nil: nudge.name
        }
    }

    private func nudgeSymbol(_ nudge: ListeningTaste.Nudge) -> String {
        switch nudge.direction {
        case .more: "plus.circle.fill"
        case .less: "minus.circle.fill"
        case nil: "circle.fill"
        }
    }

    // MARK: Sound

    @ViewBuilder
    private var soundSection: some View {
        if let sound {
            VStack(alignment: .leading, spacing: 12) {
                ListeningSectionTitle(
                    title: String(localized: "Your sound"),
                    detail: sound.isReady ? String(localized: "The songs you finish, next to your whole library") : nil
                )
                if sound.isReady {
                    traits(sound)
                    let tiles = tempoTiles(sound)
                    if !tiles.isEmpty { ListeningTileGrid(tiles: tiles) }
                    if let basis = basis(sound) {
                        Text(basis)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    keepListening(sound)
                }
            }
            .padding(.horizontal, pageMargin)
            .padding(.top, 32)
            .revealSlot(5)
        } else if soundFailed {
            ForYouSectionMessage(
                title: String(localized: "Couldn't load your sound"),
                detail: String(localized: "Check your connection and try again."), retry: refresh
            )
            .padding(.horizontal, pageMargin)
            .padding(.top, 28)
            .revealSlot(5)
        }
    }

    private func traits(_ sound: ListeningSound) -> some View {
        let scale = max(sound.traits.map { abs($0.difference) }.max() ?? 0, 0.0001)
        // allstarr's differences may be fractions or points; fractions read as percentages.
        let isFractional = scale <= 1
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Less")
                Spacer()
                Text("Your library")
                Spacer()
                Text("More")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            ForEach(sound.traits, id: \.name) { trait in
                ListeningTraitRow(trait: trait, scale: scale, isFractional: isFractional)
            }
        }
        .padding(14)
        .listeningCard()
    }

    private func tempoTiles(_ sound: ListeningSound) -> [ListeningTile] {
        var tiles: [ListeningTile] = []
        if let bpm = sound.tempo {
            tiles.append(
                ListeningTile(
                    id: "tempo", title: String(localized: "Your tempo"), value: ListeningFormatting.tempo(bpm),
                    detail: ListeningFormatting.tempoComparison(bpm, library: sound.libraryTempo),
                    symbol: "metronome.fill"
                ))
        }
        if let library = sound.libraryTempo {
            tiles.append(
                ListeningTile(
                    id: "library-tempo", title: String(localized: "Your library"),
                    value: ListeningFormatting.tempo(library),
                    symbol: "books.vertical.fill"
                ))
        }
        return tiles
    }

    private func basis(_ sound: ListeningSound) -> String? {
        switch (sound.songCount, sound.librarySongCount) {
        case (let songs?, let library?):
            String(
                localized:
                    "Based on \(ListeningFormatting.songs(songs)) you finished, compared with \(ListeningFormatting.songs(library)) in your library."
            )
        case (let songs?, nil):
            String(localized: "Based on \(ListeningFormatting.songs(songs)) you finished.")
        default:
            nil
        }
    }

    private func keepListening(_ sound: ListeningSound) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.largeTitle)
                .foregroundStyle(SongbirdColor.accent)
                .accessibilityHidden(true)
            Text("Keep listening")
                .font(.headline)
            Text(
                "Finish ^[\(sound.requiredSongCount) song](inflect: true) to see how your taste compares with your library."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if let count = sound.songCount {
                ProgressView(value: Double(min(count, sound.requiredSongCount)), total: Double(sound.requiredSongCount))
                    .tint(SongbirdColor.accent)
                    .padding(.top, 4)
                    .accessibilityLabel("Finished songs")
                    .accessibilityValue("\(count) of \(sound.requiredSongCount)")
                Text("\(count) of \(sound.requiredSongCount) so far")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(maxWidth: .infinity)
        .listeningCard()
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Capsule().fill(Color(.tertiarySystemFill)).frame(width: 76, height: 36)
                Capsule().fill(Color(.tertiarySystemFill)).frame(width: 82, height: 36)
            }
            .revealSlot(0)
            RoundedRectangle(cornerRadius: SongbirdRadius.card)
                .fill(Color(.tertiarySystemFill))
                .frame(height: 280)
                .revealSlot(1)
            RoundedRectangle(cornerRadius: SongbirdRadius.card)
                .fill(Color(.tertiarySystemFill))
                .frame(height: 220)
                .revealSlot(2)
        }
        .padding(.horizontal, pageMargin)
        .padding(.top, 16)
        .shimmering()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your taste")
    }
}

/// One sound trait: a bar from the middle (the library) toward more or less.
struct ListeningTraitRow: View {
    let trait: ListeningSound.Trait
    /// The largest difference on show, which fills half the bar.
    let scale: Double
    let isFractional: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: ListeningFormatting.traitSymbol(trait.name))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 22)
                    .accessibilityHidden(true)
                Text(ListeningFormatting.traitName(trait.name))
                    .font(.body.weight(.medium))
                Spacer(minLength: 8)
                Text(difference)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ListeningDivergingBar(value: scale > 0 ? trait.difference / scale : 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ListeningFormatting.traitName(trait.name))
        .accessibilityValue("\(ListeningFormatting.lean(trait.lean)), \(difference)")
    }

    private var difference: String {
        isFractional
            ? trait.difference.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()))
            : trait.difference.formatted(.number.precision(.fractionLength(0)).sign(strategy: .always()))
    }
}

/// A bar that grows from the middle: right in the accent for more than the library, left in teal for less.
struct ListeningDivergingBar: View {
    /// From -1 to 1.
    let value: Double
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = value.isFinite ? min(1, max(-1, value)) : 0
        GeometryReader { geometry in
            let middle = geometry.size.width / 2
            let length = clamped == 0 ? 0 : max(height, middle * abs(clamped))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.tertiarySystemFill))
                Capsule()
                    .fill(clamped >= 0 ? SongbirdColor.accent : Color(.systemTeal))
                    .frame(width: length)
                    .offset(x: clamped >= 0 ? middle : middle - length)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: clamped)
                Rectangle()
                    .fill(Color.secondary)
                    .frame(width: 2)
                    .offset(x: middle - 1)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
