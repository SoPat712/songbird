import DesignSystem
import SongbirdModels
import SwiftUI

extension EnvironmentValues {
    /// Where the words of a page's header stand: in the middle under the cover, or at the left beside it.
    @Entry fileprivate(set) var detailAlignment = HorizontalAlignment.leading
}

extension HorizontalAlignment {
    var textAlignment: TextAlignment { self == .center ? .center : .leading }
    var frameAlignment: Alignment { self == .center ? .center : .leading }
}

/// The top of every page about one thing: an album, a playlist, a mix, a genre, a decade, an artist. On an upright phone
/// the cover stands free in the middle, the words centered under it and one row of buttons under those; on its side and
/// on a tablet the words stand beside the cover. All of it lies on the cover's own colors (`ArtworkGround`), which are as
/// light or dark as the page, so everything here is written in the page's own black or white.
struct DetailHeader<Cover: View, Details: View, Actions: View>: View {
    /// What the ground takes its colors from: the page's cover, or its four. Nil while they aren't known.
    let covers: [URL]?
    /// The server's item a single cover belongs to.
    var item: String?
    /// The cover as the tile had it that opened the page.
    var openedFrom: URL?
    var shape = DetailCoverShape.square
    @ViewBuilder let cover: Cover
    @ViewBuilder let details: Details
    @ViewBuilder let actions: Actions
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.colorScheme) private var colorScheme
    @Environment(PageRoom.self) private var room: PageRoom?

    var body: some View {
        Group {
            if isPhoneLandscape {
                PhoneLandscapeHeader {
                    shaped(cover)
                } information: {
                    VStack(alignment: .leading, spacing: 16) {
                        details
                        actions
                    }
                }
            } else if widePage != nil {
                WideDetailHeader {
                    shaped(cover)
                } details: {
                    details
                } actions: {
                    actions
                }
            } else {
                upright
            }
        }
        .background {
            ArtworkGround(
                covers: covers, item: item, openedFrom: openedFrom, shape: ground, tail: tail,
                reachesEdge: widePage != nil && room?.sidebarWidth == 0)
        }
    }

    private var upright: some View {
        VStack(spacing: 0) {
            shaped(cover)
                .aspectRatio(1, contentMode: .fit)
                .containerRelativeFrame(.horizontal) { width, _ in shape.side(pageWidth: width) }
            details
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
            actions
                .padding(.top, 16)
        }
        .environment(\.detailAlignment, .center)
        // A list's row offered less height than the largest text needs, and Play gave in.
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, SongbirdSpacing.page)
        .padding(.top, shape.topMargin)
        .padding(.bottom, 10)
    }

    /// The shadow belongs to a shape behind the cover. One made from the cover itself was worked out again for every
    /// frame in which the page moved.
    @ViewBuilder private func shaped(_ cover: Cover) -> some View {
        let shadow = ShadowStyle.drop(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.3), radius: 22, y: 14)
        switch shape {
        case .square:
            let corner = RoundedRectangle(cornerRadius: SongbirdRadius.coverHero, style: .continuous)
            cover.clipShape(corner).background { corner.inset(by: 1).fill(Color(.systemGray).shadow(shadow)) }
                .accessibilityHidden(true)
        case .round:
            cover.clipShape(.circle).background { Circle().inset(by: 1).fill(Color(.systemGray).shadow(shadow)) }
                .accessibilityHidden(true)
        }
    }

    private var ground: ArtworkGroundShape {
        if showsSideColumn { return .column }
        return isPhoneLandscape || widePage != nil ? .wide : .upright
    }

    /// How far the colors go on under the first rows.
    private var tail: CGFloat {
        if showsSideColumn { return .infinity }
        return widePage != nil ? 160 : 44
    }
}

/// The lines under the cover, one below the other: in the middle, or beside a cover at its side. A view of its own,
/// since only what stands inside a `DetailHeader` knows on which side that is.
struct DetailLines<Content: View>: View {
    var spacing: CGFloat = 0
    @ViewBuilder let content: Content
    @Environment(\.detailAlignment) private var alignment

    var body: some View {
        VStack(alignment: alignment, spacing: spacing) { content }
            .multilineTextAlignment(alignment.textAlignment)
            .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
    }
}

/// The name of an album, a playlist or another thing with a page, at the head of that page.
struct DetailTitle: View {
    let title: String
    /// What kind of thing it is, which only VoiceOver says: "ALBUM".
    var kind: String?
    @Environment(\.detailAlignment) private var alignment
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title) private var size = 27

    var body: some View {
        Group {
            if widePage != nil {
                WideDetailTitle(title: title)
            } else {
                Text(title)
                    .font(.system(size: size, weight: .heavy))
                    .kerning(-0.5)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    // A long name is set a little smaller before it is cut.
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.78)
            }
        }
        .multilineTextAlignment(alignment.textAlignment)
        .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
        .accessibilityLabel(kind.map { "\($0), \(title)" } ?? title)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The line of facts under the name, with an album's quality at its end or, where that doesn't fit, under it.
struct DetailFacts: View {
    let facts: String
    /// More of them are on their way. Their line is kept free, so that nothing below it moves when they come.
    var isLoading = false
    var quality: AudioQuality?
    @Environment(\.detailAlignment) private var alignment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var size = 14
    @ScaledMetric(relativeTo: .caption2) private var badgeHeight: CGFloat = 22

    var body: some View {
        if !facts.isEmpty || isLoading || quality?.badge != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { parts.lineLimit(1) }
                VStack(alignment: alignment, spacing: 6) { parts }
            }
            .font(.system(size: size))
            .foregroundStyle(Color.primary.dimmed(0.75))
            .multilineTextAlignment(alignment.textAlignment)
            .frame(minHeight: badgeHeight)
            .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
            .geometryGroup()
        }
    }

    @ViewBuilder private var parts: some View {
        if !facts.isEmpty || isLoading { Text(facts.isEmpty ? " " : facts.breakingAfterDots) }
        if let quality { QualityBadge(quality, isInLine: true).foregroundStyle(.primary).transition(.opacity) }
    }
}
