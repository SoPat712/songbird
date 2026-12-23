import DesignSystem
import SwiftUI

/// The arrow at the end of a row that opens a page: small, semibold, quiet, and
/// not read by VoiceOver, since the row says what it opens.
struct RowChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// A row that opens something (an artist, a playlist, a mix, a saved album): one build for all of them.
/// A 48-point picture, round for an artist; the name in medium weight; one quiet
/// line under it; the arrow at the end, unless the row shows something else there or has nothing to open.
struct OpeningRowLabel<Picture: View, Trailing: View>: View {
    let title: String
    let subtitle: String
    let isRound: Bool
    /// Library lists draw a divider from the name, never under the picture.
    let showsDivider: Bool
    /// Room kept clear at the row's end, as for the A to Z slider; the divider still runs under it.
    let trailingInset: CGFloat
    let picture: Picture
    let trailing: Trailing
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    init(
        title: String, subtitle: String, isRound: Bool = false, showsDivider: Bool = false, trailingInset: CGFloat = 0,
        @ViewBuilder picture: () -> Picture, @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.isRound = isRound
        self.showsDivider = showsDivider
        self.trailingInset = trailingInset
        self.picture = picture()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            picture
                .frame(width: 48, height: 48)
                .clipShape(isRound ? AnyShape(.circle) : AnyShape(.rect(cornerRadius: SongbirdRadius.coverRow)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: titleSize, weight: .medium))
                    .foregroundStyle(.primary)
                if !subtitle.isEmpty {
                    Text(subtitle.breakingAfterDots)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.trailing, trailingInset)
        .padding(.vertical, 6)
        .frame(minHeight: 60)
        .contentShape(.rect)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(Color(.separator))
                    .frame(height: 0.5)
                    .padding(.leading, 60)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension OpeningRowLabel where Trailing == RowChevron {
    /// The usual row: it opens a page, so it ends in the arrow.
    init(
        title: String, subtitle: String, isRound: Bool = false, showsDivider: Bool = false, trailingInset: CGFloat = 0,
        @ViewBuilder picture: () -> Picture
    ) {
        self.init(
            title: title, subtitle: subtitle, isRound: isRound, showsDivider: showsDivider,
            trailingInset: trailingInset,
            picture: picture, trailing: { RowChevron() }
        )
    }
}

/// Under a long list while its next page loads: small dots centered in a row of their own.
struct MoreRowsLoading: View {
    /// What VoiceOver says, such as "Loading more albums".
    let spokenLabel: String

    var body: some View {
        LoadingDots(size: .small)
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityLabel(spokenLabel)
    }
}

extension View {
    /// A text field takes touches only on its line of text, 22 points of a box of 52: a tap near the box's edge did
    /// nothing. This lets the whole box start typing.
    func wholeBoxStartsTyping(_ startTyping: @escaping @MainActor () -> Void) -> some View {
        contentShape(.rect).onTapGesture(perform: startTyping)
    }
}
