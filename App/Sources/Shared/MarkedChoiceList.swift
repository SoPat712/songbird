import DesignSystem
import SwiftUI

/// The sources to choose from, in a popover from the button that names the chosen one. A system menu puts its
/// checkmarks in the column of the marks: the chosen row lost its logo, and the others had none to line up with it.
struct MarkedChoiceList<Rows: View>: View {
    /// What the rows say, for the width that the longest of them needs: known before the list opens, so that it opens
    /// at its size.
    let names: [String]
    var details: [String] = []
    /// The rows' height at the usual text size; names on more than one line make the list higher.
    let usualHeight: CGFloat
    /// How much of a row's width isn't words.
    var besideWords =
        MarkedChoice.markSize + MarkedChoice.checkmarkWidth
        + 2 * (MarkedChoice.spacing + MarkedChoice.margin)
    @ViewBuilder let rows: () -> Rows
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var measuredHeight: CGFloat?

    private static var edge: CGFloat { 8 }

    private var width: CGFloat {
        let size = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        func longest(_ texts: [String], _ style: UIFont.TextStyle) -> CGFloat {
            let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: size)
            return texts.map { ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }.max() ?? 0
        }
        let text = max(longest(names, .body), longest(details, .footnote))
        return min(330, text + 1 + besideWords)
    }

    var body: some View {
        let height = measuredHeight ?? usualHeight + 2 * Self.edge
        ScrollView {
            VStack(spacing: 0, content: rows)
                .padding(.vertical, Self.edge)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    measuredHeight = $0
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        // The list stands on glass of its own. It inherited the text color of the button it opens from: black, from the
        // header of an album with a pale cover, on a dark page's glass.
        .foregroundStyle(Color.primary, Color.primary.opacity(0.7), Color(.tertiaryLabel))
        .frame(width: width)
        .frame(idealHeight: height, maxHeight: height)
        .presentationSizing(.fitted)
        .presentationCompactAdaptation(.popover)
    }
}

/// The measures of a row in a `MarkedChoiceList`.
enum MarkedChoice {
    static let markSize: CGFloat = 28
    static let spacing: CGFloat = 12
    static let checkmarkWidth: CGFloat = 20
    static let margin: CGFloat = 16
    static let rowHeight: CGFloat = 44
    /// A row with a line under its name.
    static let detailedRowHeight: CGFloat = 54

    /// Stands in the marks' column for a choice without a logo.
    static func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: markSize * 0.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

/// One choice: its mark, its name and what there is to say about it, and the checkmark at the end while it is chosen.
struct MarkedChoiceRow<Mark: View>: View {
    let name: String
    var detail: String?
    var isChosen = false
    let choose: @MainActor () -> Void
    @ViewBuilder let mark: () -> Mark
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: choose) {
            HStack(spacing: MarkedChoice.spacing) {
                mark()
                    .frame(width: MarkedChoice.markSize, height: MarkedChoice.markSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name)
                        .font(.body)
                    if let detail {
                        Text(verbatim: detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .frame(width: MarkedChoice.checkmarkWidth)
                    .opacity(isChosen ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, MarkedChoice.margin)
            .frame(minHeight: detail == nil ? MarkedChoice.rowHeight : MarkedChoice.detailedRowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
