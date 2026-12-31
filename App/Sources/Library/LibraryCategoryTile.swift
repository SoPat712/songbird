import DesignSystem
import SwiftUI

/// The Library's categories in the columns a page has room for.
struct LibraryCategoryGrid<Tiles: View>: View {
    @ViewBuilder let tiles: Tiles
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin

    private var columns: Int {
        if dynamicTypeSize.isAccessibilitySize { return 1 }
        if let widePage { return widePage.contentWidth >= 900 ? 4 : 3 }
        return isPhoneLandscape ? 3 : 2
    }

    var body: some View {
        LibraryTileGrid(columns: columns) { tiles }
            .buttonStyle(.plain)
            .padding(.horizontal, pageMargin)
    }
}

/// One of the Library's categories: its symbol, its name and how many it holds.
struct LibraryCategoryTile: View {
    let title: String
    let symbol: String
    let count: Int?
    let isLoading: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var symbolSize = 19
    @ScaledMetric(relativeTo: .subheadline) private var countSize = 14

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize))
                .foregroundStyle(SongbirdColor.accent)
                .frame(width: symbolSize * 26 / 19)
                .accessibilityHidden(true)
            // A long name in another language or a count of six digits takes the line under the name.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    name
                    Spacer(minLength: 0)
                    number
                }
                VStack(alignment: .leading, spacing: 1) {
                    name
                    number
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 12 : 8)
        .frame(minHeight: 58, maxHeight: .infinity)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
        .contentShape(.rect(cornerRadius: SongbirdRadius.card))
        .contentShape(.contextMenuPreview, .rect(cornerRadius: SongbirdRadius.card))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(title), \($0.formatted())" } ?? title)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: count)
    }

    private var name: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
    }

    @ViewBuilder
    private var number: some View {
        if let count {
            Text(count, format: .number)
                .font(.system(size: countSize).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .contentTransition(.numericText(value: Double(count)))
                .transition(.opacity)
        } else if isLoading {
            RoundedRectangle(cornerRadius: SongbirdRadius.mark)
                .fill(Color(.tertiarySystemFill))
                .frame(width: 28, height: 12)
                .shimmering()
        }
    }
}
