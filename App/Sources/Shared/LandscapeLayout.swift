import SwiftUI

/// Which of a phone's two layouts a browsing page has.
enum PhonePageShape {
    case upright, sideways
}

extension EnvironmentValues {
    /// Compact height on a phone, independently of the tablet's navigation layout. A page under the player keeps the
    /// answer it had when the player covered it (`keepsLayoutUnderPlayer`).
    var isPhoneLandscape: Bool {
        phonePageShape.map { $0 == .sideways } ?? (verticalSizeClass == .compact && !isPadDevice)
    }

    /// What a browsing page is laid out for; nil outside the pages. A value of the app's own, so that the system's
    /// controls go on seeing the real size class.
    @Entry var phonePageShape: PhonePageShape?

    /// Reuses width-based grid sizing without enabling the tablet's navigation or typography.
    var usesWideContent: Bool { usesTabletLayout || isPhoneLandscape }

    /// The comfortable row width in the current browsing layout. A tablet's pages use their whole width and give
    /// what a row says columns of their own there (`WidePage`).
    var readingContentWidth: CGFloat {
        isPhoneLandscape ? 700 : .infinity
    }
}

private struct PhoneLandscapeReadingWidth: ViewModifier {
    let alignment: Alignment
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: isPhoneLandscape ? 700 : .infinity, alignment: alignment)
            .frame(maxWidth: .infinity)
    }
}

private struct PageReadingWidth: ViewModifier {
    let alignment: Alignment
    @Environment(\.readingContentWidth) private var readingContentWidth

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: readingContentWidth, alignment: alignment)
            .frame(maxWidth: .infinity)
    }
}

extension View {
    /// A list page's content at the comfortable row width, centered: the whole width except on a phone on its side.
    /// It goes on the content, so the space beside the rows still scrolls the page.
    func pageReadingWidth(alignment: Alignment = .center) -> some View {
        modifier(PageReadingWidth(alignment: alignment))
    }

    /// Centers reading content within the phone's safe area at compact height.
    func phoneLandscapeReadingWidth(alignment: Alignment = .center) -> some View {
        modifier(PhoneLandscapeReadingWidth(alignment: alignment))
    }
}

/// A compact-height cover and its information, with room for wrapped accessibility text.
struct PhoneLandscapeHeader<Artwork: View, Information: View>: View {
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let information: Information
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 24))
        layout {
            artwork
                .frame(width: DetailCoverShape.sidewaysSide, height: DetailCoverShape.sidewaysSide)
            information
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DetailCoverShape.sidewaysMargin)
        .phoneLandscapeReadingWidth()
    }
}
