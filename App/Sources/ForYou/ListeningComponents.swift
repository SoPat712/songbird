import DesignSystem
import SongbirdModels
import SwiftUI

/// Where a listening page is shown: on a browsing stack, where rows open albums and artists and the page
/// draws the system look, or in the You sheet, whose stack only pushes its own pages and which draws Settings'
/// song-tinted look.
enum ListeningContext: Hashable, Sendable {
    case browse
    case settings
}

private struct ListeningContextKey: EnvironmentKey {
    static let defaultValue = ListeningContext.browse
}

private struct ListeningSourceKey: EnvironmentKey {
    static let defaultValue: HomeSourceID? = nil
}

extension EnvironmentValues {
    var listeningContext: ListeningContext {
        get { self[ListeningContextKey.self] }
        set { self[ListeningContextKey.self] = newValue }
    }

    /// The account a listening page was opened for, which its links to other listening pages carry.
    var listeningSource: HomeSourceID? {
        get { self[ListeningSourceKey.self] }
        set { self[ListeningSourceKey.self] = newValue }
    }
}

/// The page that shows `page`, for both a browsing stack and the You sheet.
struct ListeningPageView: View {
    let page: ListeningPage
    var context = ListeningContext.browse

    var body: some View {
        switch page {
        case .stats: ListeningStatsPage(context: context)
        case .recap(let year): ListeningRecapPage(initialYear: year, context: context)
        case .taste: ListeningTastePage(context: context)
        }
    }
}

/// A `.task` identity for one account and one request, so switching either asks again.
struct ListeningTaskID<Request: Hashable>: Hashable {
    let source: ForYouSourceID
    let request: Request
}

private struct ListeningCardSurface: ViewModifier {
    var cornerRadius: CGFloat
    var isShown = true
    @Environment(\.listeningContext) private var context

    func body(content: Content) -> some View {
        if !isShown {
            content
        } else if context == .settings {
            // A light fill rather than glass: these pages hold many cards.
            content.settingsSurface(cornerRadius: cornerRadius, usesGlass: false)
        } else {
            content.background(Color(.secondarySystemBackground), in: .rect(cornerRadius: cornerRadius))
        }
    }
}

private struct ListeningPageBackground: ViewModifier {
    @Environment(\.listeningContext) private var context

    func body(content: Content) -> some View {
        switch context {
        case .browse: content.background(Color(.systemBackground))
        case .settings: content.settingsTheme()
        }
    }
}

extension View {
    /// A listening card's background: grey on the system background, Settings' light fill in the You sheet.
    /// `isShown` false leaves it off, for content that sits in a card already.
    func listeningCard(cornerRadius: CGFloat = SongbirdRadius.card, isShown: Bool = true) -> some View {
        modifier(ListeningCardSurface(cornerRadius: cornerRadius, isShown: isShown))
    }

    /// The page behind a listening page, for where it's shown.
    func listeningPageBackground() -> some View {
        modifier(ListeningPageBackground())
    }
}

/// Cards two to a row, both as tall as the taller one; one left over has the whole row.
struct PairedCards: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let rows = rowHeights(width: width, subviews: subviews)
        return CGSize(width: width, height: rows.reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (row, height) in rowHeights(width: bounds.width, subviews: subviews).enumerated() {
            let first = row * 2
            for index in first..<min(first + 2, subviews.count) {
                let width = cardWidth(index, in: bounds.width, count: subviews.count)
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + CGFloat(index - first) * (width + spacing), y: y),
                    proposal: ProposedViewSize(width: width, height: height))
            }
            y += height + spacing
        }
    }

    private func rowHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: 2).map { first in
            (first..<min(first + 2, subviews.count)).map { index in
                let width = cardWidth(index, in: width, count: subviews.count)
                return subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            }.max() ?? 0
        }
    }

    private func cardWidth(_ index: Int, in width: CGFloat, count: Int) -> CGFloat {
        let isAlone = index == count - 1 && index.isMultiple(of: 2)
        return isAlone ? width : max(0, (width - spacing) / 2)
    }
}

/// A section heading on a listening page, with an optional line under it.
struct ListeningSectionTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        // The name and its line as on every other page (`SectionHeading`); the line was a size larger here.
        SectionHeading(title: title, detail: detail.map { Text($0) })
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One headline number.
struct ListeningTile: Identifiable, Hashable {
    let id: String
    let title: String
    let value: String
    var detail: String?
    let symbol: String
}

struct ListeningStatTile: View {
    let tile: ListeningTile
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: tile.symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .accessibilityHidden(true)
                Text(tile.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(tile.value)
                .font(.title.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            if let detail = tile.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        // Two tiles in a row match heights; one on its own is as tall as its words.
        .frame(
            maxWidth: .infinity, maxHeight: dynamicTypeSize.isAccessibilitySize ? nil : .infinity,
            alignment: .topLeading
        )
        .listeningCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tile.title)
        .accessibilityValue([tile.value, tile.detail].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Headline numbers two to a row (one at accessibility sizes); an odd last tile spans the row.
struct ListeningTileGrid: View {
    let tiles: [ListeningTile]
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns =
            dynamicTypeSize.isAccessibilitySize ? 1 : widePage == nil ? 2 : WidePage.tileColumns(count: tiles.count)
        let rows = stride(from: 0, to: tiles.count, by: columns).map {
            Array(tiles[$0..<min($0 + columns, tiles.count)])
        }
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(row) { tile in
                        ListeningStatTile(tile: tile)
                            .gridCellColumns(row.count < columns ? columns : 1)
                    }
                }
            }
        }
    }
}

/// A song on a listening page: the row every list of songs uses (`SongRowLabel`), with its rank before it and what
/// the page counts after it, plays or how long ago.
struct ListeningSongRow: View {
    let rank: Int?
    let track: PlayableTrack
    /// "12 plays", or "3 min ago".
    let trailing: String
    @ScaledMetric(relativeTo: .subheadline) private var rankWidth: CGFloat = 24

    var body: some View {
        HStack(spacing: 12) {
            if let rank {
                Text(rank.formatted())
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: rankWidth, alignment: .trailing)
            }
            SongRowLabel(song: LibraryTrack(track: track), subtitle: MediaTitleFormatting.artist(track.artist))
            Text(trailing)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            rank.map { String(localized: "Number \($0), \(MediaTitleFormatting.song(track.title))") }
                ?? MediaTitleFormatting.song(track.title)
        )
        .accessibilityValue(
            [MediaTitleFormatting.artist(track.artist), trailing].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// A ranked artist or album: rank, artwork, two lines and the play count.
struct ListeningRankRow: View {
    let rank: Int?
    let title: String
    var subtitle: String?
    let playCount: Int
    let artworkURL: URL?
    var isArtist = false
    var detail: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var rankWidth: CGFloat = 24

    var body: some View {
        HStack(spacing: 12) {
            if let rank {
                Text(rank.formatted())
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: rankWidth, alignment: .trailing)
            }
            ListeningArtwork(name: title, url: artworkURL, isArtist: isArtist, size: 48)
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(detail ?? ListeningFormatting.plays(playCount))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
        .frame(minHeight: 60)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rank.map { String(localized: "Number \($0), \(title)") } ?? title)
        .accessibilityValue(
            [subtitle, detail ?? ListeningFormatting.plays(playCount)].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Square album artwork, or a round artist picture that falls back to the artist's initial.
struct ListeningArtwork: View {
    let name: String
    let url: URL?
    var isArtist = false
    let size: CGFloat
    var cornerRadius: CGFloat = SongbirdRadius.coverRow

    var body: some View {
        if isArtist {
            InitialAvatar(name: name, imageURL: url, size: size, color: SongbirdColor.accentFill)
        } else {
            ArtworkImage(url: url, cornerRadius: cornerRadius)
                .frame(width: size, height: size)
        }
    }
}

/// An album or artist in a sideways row: artwork, name and one line under it.
struct ListeningCoverCard: View {
    let title: String
    var subtitle: String?
    let artworkURL: URL?
    var isArtist = false
    var rank: Int?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let size = (isArtist ? ShelfCover.artist : .regular).side(at: dynamicTypeSize)
        VStack(alignment: .leading, spacing: 5) {
            ListeningArtwork(
                name: title, url: artworkURL, isArtist: isArtist, size: size, cornerRadius: SongbirdRadius.cover)
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .padding(.top, -3)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: size, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rank.map { String(localized: "Number \($0), \(title)") } ?? title)
        .accessibilityValue(subtitle ?? "")
    }
}

/// A top artist in its own card: the rank in the corner (the first in the accent), a large round photo, and
/// the name and plays under it.
struct ListeningRankedArtistCard: View {
    let rank: Int
    let name: String
    let playCount: Int
    let artworkURL: URL?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var photoSize: CGFloat = 112

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "#\(rank)")
                .font(.title3.weight(.heavy))
                .monospacedDigit()
                .foregroundStyle(rank == 1 ? AnyShapeStyle(SongbirdColor.accent) : AnyShapeStyle(.secondary))
            ListeningArtwork(name: name, url: artworkURL, isArtist: true, size: photoSize)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    // Two lines kept for every name, so the cards in a row line up.
                    .lineLimit(
                        dynamicTypeSize.isAccessibilitySize ? 6 : 2, reservesSpace: !dynamicTypeSize.isAccessibilitySize
                    )
                Text(ListeningFormatting.plays(playCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: photoSize + 28, alignment: .leading)
        .background(
            Color(.secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: SongbirdRadius.card, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: SongbirdRadius.card, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Number \(rank), \(name)"))
        .accessibilityValue(ListeningFormatting.plays(playCount))
    }
}

/// Library pages for the songs, artists and albums on a listening page, when allstarr sent their ids.
enum ListeningLinks {
    static func album(_ album: ListeningStats.Album) -> AnyHashable? {
        guard let id = album.id else { return nil }
        return AnyHashable(
            AlbumSummary(
                id: id, title: album.title, artist: album.artist ?? "", year: album.year, artworkURL: album.artworkURL
            ))
    }

    static func artist(_ artist: ListeningStats.Artist) -> AnyHashable? {
        guard let id = artist.id else { return nil }
        return AnyHashable(ArtistSummary(id: id, name: artist.name, artworkURL: artist.artworkURL))
    }

    static func artist(_ artist: ListeningTaste.Strength) -> AnyHashable? {
        guard let id = artist.id else { return nil }
        return AnyHashable(ArtistSummary(id: id, name: artist.name, artworkURL: artist.artworkURL))
    }

    /// A song opens its album, or else its artist; there's no page for a song on its own.
    static func song(_ song: ListeningStats.Song) -> AnyHashable? {
        if let albumId = song.albumId {
            return AnyHashable(
                AlbumSummary(
                    id: albumId, title: song.album ?? song.title, artist: song.artist ?? "", artworkURL: song.artworkURL
                ))
        }
        if let artistId = song.artistId {
            return AnyHashable(ArtistSummary(id: artistId, name: song.artist ?? ""))
        }
        return nil
    }
}

/// Opens an album or artist from a listening row on a browsing stack. The You sheet's stack can't push library
/// pages, so there the row just shows.
struct ListeningItemLink<Label: View>: View {
    let value: AnyHashable?
    @ViewBuilder let label: Label
    @Environment(\.listeningContext) private var context

    var body: some View {
        if context == .browse, let value {
            NavigationLink(value: value) { label }
                .buttonStyle(.plain)
        } else {
            label
        }
    }
}

/// Opens another listening page: by value on a browsing stack, directly in the You sheet, whose stack doesn't
/// reach value destinations.
struct ListeningPageLink<Label: View>: View {
    let page: ListeningPage
    @ViewBuilder let label: Label
    @Environment(\.listeningContext) private var context
    @Environment(\.listeningSource) private var source

    var body: some View {
        switch context {
        case .browse:
            NavigationLink(
                value: AnyHashable(
                    ListeningDestination(
                        source: source ?? HomeSourceID(accountID: nil, connection: nil), page: page
                    ))
            ) { label }
            .buttonStyle(.plain)
        case .settings:
            NavigationLink {
                ListeningPageView(page: page, context: .settings).keepsPhoneLayout()
            } label: {
                label
            }
            .buttonStyle(.plain)
        }
    }
}

/// A card that leads to another listening page.
struct ListeningLinkCard: View {
    let title: String
    let detail: String
    let symbol: String
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 40

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(SongbirdColor.accent)
                .frame(width: iconSize, height: iconSize)
                .background(SongbirdColor.accentTint, in: .circle)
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
            .frame(maxWidth: .infinity, alignment: .leading)
            RowChevron()
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .listeningCard()
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A row of choices above what they change, like the releases filters: periods, years or taste layers.
struct ListeningChips<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    @Environment(\.listeningContext) private var context

    var body: some View {
        FilterChips(options: options, selection: $selection, unselectedFill: unselectedFill, title: title)
    }

    private var unselectedFill: Color {
        context == .settings ? Color.white.opacity(0.1) : Color(.secondarySystemBackground)
    }
}

/// A strength or share from 0 to 1, drawn as a filled track of the accent's lighter step.
struct ListeningMeter: View {
    let fraction: Double
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
        Capsule()
            .fill(SongbirdColor.accentTint)
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(SongbirdColor.accent)
                        .frame(width: clamped > 0 ? max(height, geometry.size.width * clamped) : 0)
                        // Fresh numbers replacing cached ones grow or shrink the bar instead of jumping.
                        .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: clamped)
                }
            }
            .accessibilityHidden(true)
    }
}

/// A name with a meter under it, such as a tag's strength or a genre's share of plays.
struct ListeningMeterRow: View {
    let name: String
    let fraction: Double
    /// The number shown at the end, such as "82" or "120 plays".
    let value: String
    var accessibilityValue: String?
    var badge: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(SongbirdColor.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(SongbirdColor.accentTint, in: .capsule)
                        .fixedSize()
                }
                Spacer(minLength: 8)
                Text(value)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: value)
            }
            ListeningMeter(fraction: fraction)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name, badge].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(accessibilityValue ?? value)
    }
}

/// A "Show all" or "Show fewer" switch for a long list.
struct ListeningShowAllButton: View {
    let total: Int
    @Binding var showsAll: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : SongbirdMotion.list) { showsAll.toggle() }
        } label: {
            Text(showsAll ? String(localized: "Show fewer") : String(localized: "Show all \(total)"))
                .font(.subheadline)
                .foregroundStyle(SongbirdColor.accent)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A sideways row of covers or artists.
struct ListeningCarousel<Item, Card: View>: View {
    let items: [Item]
    /// The room before the first card, matching the page's edge.
    var inset: CGFloat?
    @ViewBuilder let card: (Int, Item) -> Card
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        ScrollView(.horizontal) {
            // A plain stack measures every card, so a two-line name and its plays line are never cut off;
            // a lazy stack sized the row from its first cards. The shelves hold at most a few dozen cards.
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    card(index, item)
                }
            }
            .padding(.horizontal, inset ?? pageMargin)
        }
        .scrollIndicators(.hidden)
    }
}

/// The stats page's shape while nothing is saved yet: four tiles, a chart and a few rows.
struct ListeningSkeleton: View {
    var label = String(localized: "Loading your listening")
    @Environment(\.widePage) private var widePage
    @ScaledMetric(relativeTo: .title) private var tileHeight: CGFloat = 92

    var body: some View {
        let columns = widePage == nil ? 2 : 4
        VStack(alignment: .leading, spacing: 12) {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(0..<(4 / columns), id: \.self) { row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { column in
                            RoundedRectangle(cornerRadius: SongbirdRadius.card)
                                .fill(Color(.tertiarySystemFill))
                                .frame(height: tileHeight)
                                .revealSlot(row * columns + column)
                        }
                    }
                }
            }
            RoundedRectangle(cornerRadius: SongbirdRadius.card)
                .fill(Color(.tertiarySystemFill))
                .frame(height: 210)
                .padding(.top, 12)
                .revealSlot(4)
            ShimmerSkeletonBar(width: 140, height: 22)
                .padding(.top, 18)
                .revealSlot(5)
            ForEach(0..<4, id: \.self) { index in
                ShimmerSkeletonRow(index: index, artworkSize: 48)
                    .revealSlot(6 + index)
            }
        }
        .shimmering()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// The friendly empty, unavailable and error states the listening pages share.
struct ListeningMessage: View {
    let title: String
    let detail: String
    var symbol = "chart.bar.xaxis"

    var body: some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(detail))
            .padding(.top, 24)
    }
}
