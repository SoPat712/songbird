import DesignSystem
import SongbirdModels
import SwiftUI

struct ForYouDailyMixCard: View {
    let mix: ForYouStoredMix
    let isLoading: Bool
    /// The picture's size where a row of them fills a wide page (`cover(on:count:textSize:)`); nil is a shelf's cover.
    var cover: CGSize?
    let open: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 14

    private var width: CGFloat { cover?.width ?? ShelfCover.featured.side(at: dynamicTypeSize) }

    /// The daily mixes lead the page: on a wide one so many of them stand from margin to margin.
    static func cover(on page: WidePage, count: Int, textSize: DynamicTypeSize) -> CGSize {
        let narrowest = max(164, ShelfCover.featured.side(at: textSize))
        let shape = page.leadingCovers(count: count, narrowest: narrowest, spacing: 12)
        return CGSize(
            width: WidePage.columnWidth(in: page.contentWidth, columns: shape.columns, spacing: 12),
            height: shape.height)
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 5) {
                ForYouMixArtwork(
                    mix: mix, size: width, height: cover?.height, cornerRadius: SongbirdRadius.cover,
                    isLoading: isLoading)
                Text(mix.summary.name)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if !mix.subtitle.isEmpty {
                    Text(mix.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .padding(.top, -3)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!mix.isReady || isLoading)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(mix.summary.name), \(mix.subtitle)")
        .accessibilityValue(isLoading ? String(localized: "Loading") : "")
        .accessibilityHint(mix.isReady ? String(localized: "Open mix") : "")
    }
}

/// An even Made for you tile: the cover runs down the tile's left edge, and the title and subtitle share three lines, so
/// every row lines up.
struct ForYouMixTile: View {
    static let baseHeight: CGFloat = 60

    let mix: ForYouStoredMix
    let isLoading: Bool
    let open: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = ForYouMixTile.baseHeight
    @ScaledMetric(relativeTo: .caption) private var serviceIconSize: CGFloat = 14

    var body: some View {
        Button(action: open) {
            if dynamicTypeSize.isAccessibilitySize {
                // Large text wraps freely, so the tile grows instead of cutting titles short.
                HStack(spacing: 10) {
                    ForYouMixArtwork(mix: mix, size: 44, cornerRadius: SongbirdRadius.coverRow, isLoading: isLoading)
                    labels(subtitleLines: nil)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.control))
                .contentShape(.rect(cornerRadius: SongbirdRadius.control))
            } else {
                HStack(spacing: 10) {
                    ForYouMixArtwork(mix: mix, size: height, cornerRadius: 0, isLoading: isLoading)
                    // Three lines fit: a name of one line leaves two to the line under it.
                    ViewThatFits(in: .vertical) {
                        labels(subtitleLines: 2)
                        labels(subtitleLines: 1)
                    }
                }
                .padding(.trailing, 8)
                .frame(
                    maxWidth: .infinity, minHeight: height, maxHeight: height,
                    alignment: .leading
                )
                .background(Color(.secondarySystemBackground))
                .clipShape(.rect(cornerRadius: SongbirdRadius.control))
                .contentShape(.rect(cornerRadius: SongbirdRadius.control))
            }
        }
        .buttonStyle(.plain)
        .disabled(!mix.isReady || isLoading)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            mix.isFromYourServices ? mix.serviceAccessibilityLabel : "\(mix.summary.name), \(mix.subtitle)"
        )
        .accessibilityValue(isLoading ? String(localized: "Loading") : "")
        .accessibilityHint(mix.isReady ? String(localized: "Open mix") : "")
    }

    private func labels(subtitleLines: Int?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(mix.summary.name)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            if mix.isFromYourServices {
                HStack(alignment: .top, spacing: 4) {
                    if let provider = mix.serviceProvider {
                        SongProviderIcon(provider: provider, size: serviceIconSize)
                    }
                    if dynamicTypeSize.isAccessibilitySize {
                        Text(mix.serviceLine)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        // One line, so it fits the tile under a name of two: the whole of it, or the service alone.
                        ViewThatFits(in: .horizontal) {
                            Text(mix.serviceLine).lineLimit(1)
                            Text(mix.serviceName).lineLimit(1)
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                let subtitle = mix.tileSubtitle
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(subtitleLines)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Made for you as stacks: columns three mixes tall, filled from the top, two to a screen, swiping sideways.
/// A column fills before the next one starts, so the last column is the only short one and the shelf ends with it.
/// It was pages of six laid out across and then down: a last page of three put two mixes side by side over a third
/// and left the rest of the page empty.
struct ForYouMixPages: View {
    let mixes: [ForYouStoredMix]
    let openingMixID: String?
    let open: @MainActor (ForYouStoredMix) -> Void
    /// Offline, whether a mix has nothing on the phone: its tile is greyed and still opens.
    var isUnavailable: (ForYouStoredMix) -> Bool = { _ in false }
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    /// As many mixes across a wide page as there is room for the names in.
    static func columns(on page: WidePage) -> Int {
        WidePage.cardCount(in: page.contentWidth, narrowest: 240, spacing: 12)
    }

    /// Landscape trades a row for a column, keeping six on screen in the shorter screen. A few mixes take fewer rows:
    /// the columns fill one after the other, and four in rows of three left two empty places beside the last one.
    static func shape(isPhoneLandscape: Bool, count: Int? = nil) -> (rows: Int, columns: Int) {
        let full = isPhoneLandscape ? (rows: 2, columns: 3) : (rows: 3, columns: 2)
        guard let count, count > 0 else { return full }
        return (min(full.rows, (count + full.columns - 1) / full.columns), full.columns)
    }

    var body: some View {
        let shape =
            widePage.map { WidePage.stackShape(count: mixes.count, columns: Self.columns(on: $0)) }
            ?? Self.shape(isPhoneLandscape: isPhoneLandscape, count: mixes.count)
        let stacks = ForYouFormatting.pages(mixes, size: shape.rows, isReady: \.isReady)
        let peeks = stacks.count > shape.columns
        if dynamicTypeSize.isAccessibilitySize {
            // Large text gets every mix in one column instead of stacks too tall to swipe.
            VStack(spacing: 12) {
                ForEach(Array(stacks.joined().enumerated()), id: \.element.id) { index, mix in
                    tile(mix)
                        .revealSlot(index)
                }
            }
            .padding(.horizontal, pageMargin)
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(stacks.enumerated()), id: \.offset) { stackIndex, stack in
                        VStack(spacing: 12) {
                            ForEach(Array(stack.enumerated()), id: \.element.id) { index, mix in
                                tile(mix)
                                    .revealSlot(stackIndex * shape.rows + index)
                            }
                        }
                        // A sliver of the next stack shows there's more to swipe to.
                        .containerRelativeFrame(.horizontal) { length, _ in
                            ((peeks ? length - 12 : length) - 12 * CGFloat(shape.columns - 1)) / CGFloat(shape.columns)
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, pageMargin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }

    private func tile(_ mix: ForYouStoredMix) -> some View {
        ForYouMixTile(mix: mix, isLoading: openingMixID == mix.id) { open(mix) }
            .offlineDimmed(isUnavailable(mix)) { open(mix) }
            .transition(.opacity)
    }
}

/// Made for you's loading tiles, sized like the real ones so the section keeps its height as they arrive.
struct ForYouMixGridSkeleton: View {
    let columns: Int
    let rows: Int
    /// Offline, where nothing was saved: the same shapes, standing still, as nothing is on its way.
    var isStill = false
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = ForYouMixTile.baseHeight

    var body: some View {
        let grid = Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            ForEach(0..<rows, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        tile
                            .revealSlot(row * columns + column)
                    }
                }
            }
        }
        Group {
            if isStill { grid } else { grid.shimmering() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isStill ? Text("Nothing saved to show offline") : Text("Loading personal mixes"))
    }

    private var tile: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Color(.tertiarySystemFill))
                .frame(width: height, height: height)
            VStack(alignment: .leading, spacing: 4) {
                Text("Loading mix")
                    .font(.footnote)
                Text("Made for you")
                    .font(.caption)
            }
            .lineLimit(1)
            .redacted(reason: .placeholder)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: SongbirdRadius.control))
    }
}

private struct ForYouMixArtwork: View {
    let mix: ForYouStoredMix
    let size: CGFloat
    var height: CGFloat?
    let cornerRadius: CGFloat
    let isLoading: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if mix.isReady {
                MixArtwork(summary: mix.summary, cornerRadius: cornerRadius)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color(.tertiarySystemFill))
                Image(systemName: stateSymbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if isLoading {
                Group {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(Color(.secondarySystemBackground))
                    LoadingDots(size: .small)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoading)
        .frame(width: size, height: height ?? size)
        .accessibilityHidden(true)
    }

    private var stateSymbol: String {
        switch mix.summary.state {
        case .building: "hourglass"
        case .needsListening: "clock"
        case .empty: "music.note"
        case .ready: "music.note"
        }
    }
}

struct ForYouReleaseCard: View {
    let release: AllstarrRelease
    let isLoading: Bool
    let open: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = ShelfCover.regular.side(at: dynamicTypeSize)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                ArtworkImage(url: release.coverURL, cornerRadius: SongbirdRadius.cover, placeholder: .album)
                    .frame(width: side, height: side)
                    .overlay {
                        if isLoading {
                            Group {
                                RoundedRectangle(cornerRadius: SongbirdRadius.cover).fill(
                                    Color(.secondarySystemBackground))
                                LoadingDots(size: .small)
                            }
                            .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoading)
                Text(MediaTitleFormatting.album(release.title))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text("\(MediaTitleFormatting.artist(release.artist.name)) · \(ForYouFormatting.kind(release))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .padding(.top, -2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: side, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            "\(MediaTitleFormatting.album(release.title)), \(MediaTitleFormatting.artist(release.artist.name)), \(ForYouFormatting.kind(release))"
        )
        .accessibilityValue(isLoading ? String(localized: "Loading") : "")
        .accessibilityHint("Open release")
        .albumContextMenu(release.album)
        .prefetchExternalAlbum(id: release.albumId)
    }
}

struct ForYouSectionMessage: View {
    let title: String
    let detail: String
    var retry: (@MainActor () async -> Void)?

    var body: some View {
        if let retry {
            // A part of the page that failed looks as it does everywhere.
            InlineLoadError(message: title, spokenRetryLabel: String(localized: "\(title). Try again"), retry: retry)
                .frame(maxWidth: .infinity)
        } else {
            // Nothing failed: a section with nothing in it yet says so in two quiet lines.
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ForYouCarouselSkeleton: View {
    let cover: ShelfCover
    let cornerRadius: CGFloat
    /// Offline, where nothing was saved: the same shapes, standing still, as nothing is on its way.
    var isStill = false
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var featuredTitleSize: CGFloat = 14

    /// The shapes' size and number: on a wide page those of the row they stand in for, which reaches across it.
    private var shape: (size: CGSize, count: Int) {
        let side = cover.side(at: dynamicTypeSize)
        guard let widePage else { return (CGSize(width: side, height: side), 3) }
        if case .featured = cover {
            // A server makes a handful of daily mixes; four of them fill every page.
            return (ForYouDailyMixCard.cover(on: widePage, count: 4, textSize: dynamicTypeSize), 4)
        }
        return (CGSize(width: side, height: side), Int((widePage.contentWidth / (side + 12)).rounded(.up)))
    }

    /// On a wide page the bars are the lines of the cards they stand in for, so nothing below moves.
    private var nameFont: Font {
        guard widePage != nil else { return .subheadline }
        if case .featured = cover { return .system(size: featuredTitleSize, weight: .semibold) }
        return .footnote.weight(.semibold)
    }

    var body: some View {
        let shape = shape
        ScrollView(.horizontal) {
            let shapes = HStack(alignment: .top, spacing: 12) {
                ForEach(0..<shape.count, id: \.self) { index in
                    VStack(alignment: .leading, spacing: widePage == nil ? 5 : 2) {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .fill(Color(.tertiarySystemFill))
                            .frame(width: shape.size.width, height: shape.size.height)
                            .padding(.bottom, widePage == nil ? 0 : 3)
                        Text("Loading music")
                            .font(nameFont)
                            .redacted(reason: .placeholder)
                        Text("Made for you")
                            .font(.caption)
                            .redacted(reason: .placeholder)
                    }
                    .frame(width: shape.size.width, alignment: .leading)
                    .revealSlot(index)
                }
            }
            .padding(.horizontal, pageMargin)
            if isStill { shapes } else { shapes.shimmering() }
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(isStill)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isStill ? Text("Nothing saved to show offline") : Text("Loading music"))
    }
}
