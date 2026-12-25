import DesignSystem
import SongbirdModels
import SwiftUI

/// What For You's listening section shows; nil hides the section, as on a server without stats or taste.
struct ForYouListeningCard: Equatable {
    let source: HomeSourceID
    /// The last 30 days, shared with the stats page's 30 days so either one's answer shows at once in the other.
    var summary: ListeningStats?
    var isLoading = false
    var showsStats = true
    var showsTaste = false
    var recapYear = ListeningFormatting.defaultRecapYear()
}

/// The last 30 days at a glance, leading to Your listening, with the Recap and Your taste beside it.
struct ForYouListeningSection: View {
    let card: ForYouListeningCard
    var now = Date.now
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.calendar) private var calendar
    #if DEBUG
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    #endif

    var body: some View {
        section
            #if DEBUG
        // The `for-you-listening` and `for-you-recap` routes open Your listening or this year's Recap from
        // here, for a screenshot.
        .task {
            guard let name = UITestSupport.route?.name, ["for-you-listening", "for-you-recap"].contains(name),
                !UITestRouteSession.shared.isFinished, card.showsStats, let router
            else { return }
            router.show(
                ListeningDestination(
                    source: card.source, page: name == "for-you-recap" ? .recap(year: card.recapYear) : .stats
                ))
        }
            #endif
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: String(localized: "Your listening"))
                .padding(.horizontal, pageMargin)
            Group {
                if let widePage, card.showsStats, !dynamicTypeSize.isAccessibilitySize {
                    // The tiles take the last column of the mixes below, and end level with the numbers.
                    HStack(spacing: 12) {
                        ListeningPageLink(page: .stats) { summary }
                            .accessibilityHint("Opens your listening")
                        VStack(spacing: 12) { tiles(isRow: true) }
                            .frame(
                                width: WidePage.columnWidth(
                                    in: widePage.contentWidth, columns: ForYouMixPages.columns(on: widePage),
                                    spacing: 12))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 12) {
                        if card.showsStats {
                            ListeningPageLink(page: .stats) { summary }
                                .accessibilityHint("Opens your listening")
                        }
                        let layout =
                            dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(spacing: 12))
                            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                        layout { tiles() }
                            // Both tiles take the taller one's height.
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, pageMargin)
        }
        .environment(\.listeningSource, card.source)
        .environment(\.listeningContext, .browse)
    }

    @ViewBuilder
    private func tiles(isRow: Bool = false) -> some View {
        if card.showsStats {
            ListeningPageLink(page: .recap(year: card.recapYear)) {
                ForYouListeningTile(
                    title: String(localized: "Recap"), detail: recapDetail, symbol: "calendar", isRow: isRow
                )
            }
            .accessibilityHint("Opens your Recap")
        }
        if card.showsTaste {
            ListeningPageLink(page: .taste) {
                ForYouListeningTile(
                    title: String(localized: "Your taste"),
                    detail: String(localized: "Lately, usually and your sound"), symbol: "waveform", isRow: isRow
                )
            }
            .accessibilityHint("Opens your taste")
        }
    }

    private var recapDetail: String {
        card.recapYear == calendar.component(.year, from: now)
            ? String(localized: "Your \(String(card.recapYear)) so far")
            : String(localized: "Your \(String(card.recapYear)) in music")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LAST 30 DAYS")
                    .font(.footnote.weight(.semibold))
                    .tracking(0.4)
                    .foregroundStyle(.secondary)
                Spacer()
                RowChevron()
            }
            PlaceholderReveal(isPlaceholder: card.summary == nil && card.isLoading, alignment: .leading, spacing: 10) {
                if let stats = card.summary, !stats.isEmpty {
                    figures(stats)
                        .revealSlot(0)
                    if stats.timeline.count > 1 {
                        ListeningSparkline(buckets: stats.timeline)
                            .frame(height: 44)
                            .revealSlot(1)
                    }
                    if let artist = stats.topArtists.first {
                        Text("Most played: \(MediaTitleFormatting.artist(artist.name))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            .revealSlot(2)
                    }
                } else {
                    Text(
                        card.summary == nil
                            ? String(localized: "See your top songs, artists and albums, and when you listen.")
                            : String(localized: "Nothing played in the last 30 days yet.")
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .revealSlot(0)
                }
            } placeholder: {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: "1,234 plays · 52 hr")
                            .font(.title2.bold())
                        // Beside the tiles the card keeps its height as the numbers arrive.
                        if widePage != nil { Text(verbatim: "plays").font(.caption) }
                    }
                    .redacted(reason: .placeholder)
                    .revealSlot(0)
                    RoundedRectangle(cornerRadius: SongbirdRadius.chip)
                        .fill(Color(.tertiarySystemFill))
                        .frame(height: 44)
                        .revealSlot(1)
                    if widePage != nil {
                        Text(verbatim: "Most played: Artist name")
                            .font(.subheadline)
                            .redacted(reason: .placeholder)
                            .revealSlot(2)
                    }
                }
                .shimmering()
            }
        }
        .padding(16)
        // As tall as the tiles where they stand beside it.
        .frame(
            maxWidth: .infinity, maxHeight: widePage != nil && card.showsStats ? .infinity : nil,
            alignment: .topLeading
        )
        .listeningCard()
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Your listening, last 30 days"))
        .accessibilityValue(summaryValue)
    }

    private func figures(_ stats: ListeningStats) -> some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 24))
        return layout {
            figure(
                ListeningFormatting.count(stats.playCount),
                label: stats.playCount == 1 ? String(localized: "play") : String(localized: "plays")
            )
            if let time = stats.estimatedTime, time > 0 {
                figure(ListeningFormatting.time(time), label: String(localized: "listening"))
            }
            if let artists = stats.uniqueArtists {
                figure(
                    ListeningFormatting.count(artists),
                    label: artists == 1 ? String(localized: "artist") : String(localized: "artists")
                )
            }
        }
    }

    private func figure(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.title2.bold())
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var summaryValue: String {
        guard let stats = card.summary else {
            return card.isLoading ? String(localized: "Loading") : ""
        }
        var parts = [ListeningFormatting.plays(stats.playCount)]
        if let time = stats.estimatedTime, time > 0 { parts.append(ListeningFormatting.time(time)) }
        if let artists = stats.uniqueArtists { parts.append(ListeningFormatting.artists(artists)) }
        if let artist = stats.topArtists.first {
            parts.append(String(localized: "Most played: \(MediaTitleFormatting.artist(artist.name))"))
        }
        return parts.joined(separator: ", ")
    }
}

/// A small For You tile leading to the Recap or Your taste.
private struct ForYouListeningTile: View {
    let title: String
    let detail: String
    let symbol: String
    /// The symbol stands before the words instead of over them, where the tiles are stacked.
    var isRow = false

    var body: some View {
        let layout =
            isRow
            ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        layout {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(SongbirdColor.accent)
                .frame(width: isRow ? 28 : nil)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isRow ? .leading : .topLeading)
        .listeningCard()
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
