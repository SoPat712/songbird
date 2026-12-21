import SwiftUI

extension EnvironmentValues {
    /// Compact height on a phone, independently of the tablet's navigation layout.
    var isPhoneLandscape: Bool {
        verticalSizeClass == .compact && !isPadDevice
    }

    /// Reuses width-based grid sizing without enabling the tablet's navigation or typography.
    var usesWideContent: Bool { usesTabletLayout || isPhoneLandscape }

    /// The comfortable row width in the current browsing layout.
    var readingContentWidth: CGFloat {
        isPhoneLandscape ? 700 : usesTabletLayout ? 900 : .infinity
    }
}

private struct PhoneLandscapeReadingWidth: ViewModifier {
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: isPhoneLandscape ? 700 : .infinity)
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
    /// A list page's content at the comfortable row width, centered: the whole width on a phone, less on its side
    /// and on a tablet. It goes on the content, so the space beside the rows still scrolls the page.
    func pageReadingWidth(alignment: Alignment = .center) -> some View {
        modifier(PageReadingWidth(alignment: alignment))
    }

    /// Centers reading content within the phone's safe area at compact height.
    func phoneLandscapeReadingWidth() -> some View {
        modifier(PhoneLandscapeReadingWidth())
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
                .frame(width: 180, height: 180)
                .accessibilityHidden(true)
            information
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .phoneLandscapeReadingWidth()
    }
}
