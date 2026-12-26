import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The round button beside the result tabs that opens and closes the filter for the results.
struct SearchNarrowingButton: View {
    let isOpen: Bool
    let toggle: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.subheadline.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 36, height: 36)
                .foregroundStyle(isOpen ? SongbirdColor.onAccent : Color.primary)
                .background(isOpen ? SongbirdColor.accent : Color(.secondarySystemBackground), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter the results")
        .accessibilityAddTraits(isOpen ? [.isSelected] : [])
        // As high as the tabs beside it, whose 44-point targets overlap the rows around them too.
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -4)
    }
}

/// The filter under the result tabs: words to look for among the results, and which source they come from.
struct SearchNarrowingRow: View {
    @Binding var narrowing: SearchNarrowing
    /// Where the results come from. With one place there is nothing to choose, and the field has the row to itself.
    let places: [SearchPlace]
    /// Set as the button opens the row, so the field is ready to type in; a row that comes back with its tab or its
    /// page leaves the keyboard down.
    @Binding var takesFocus: Bool
    @FocusState private var isFocused: Bool
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            field
            // A chosen source stays in reach when a newer answer no longer has it.
            if places.count > 1 || narrowing.place != nil {
                // The keyboard would cover half of the list.
                SearchPlaceMenu(places: places, chosen: $narrowing.place) { isFocused = false }
            }
        }
        .padding(.horizontal, pageMargin)
        .padding(.top, -2)
        .padding(.bottom, 6)
        .onAppear {
            guard takesFocus else { return }
            takesFocus = false
            isFocused = true
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter these results", text: $narrowing.words)
                .focused($isFocused)
                // Names are typed here, which a correction would turn into other words.
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
            if !narrowing.words.isEmpty {
                Button {
                    narrowing.words = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the filter")
                .padding(.vertical, -2)
            }
        }
        .font(.callout)
        .padding(.leading, 13)
        .frame(minHeight: 40)
        .background(Color(.secondarySystemBackground), in: .capsule)
        .frame(minHeight: 44)
        // The text itself is lower than a finger; anywhere on the field starts typing.
        .contentShape(.rect)
        .onTapGesture { isFocused = true }
    }
}

/// "All sources", or the one the results are narrowed to, with every place they come from to choose from.
private struct SearchPlaceMenu: View {
    let places: [SearchPlace]
    @Binding var chosen: SearchPlace?
    let opens: @MainActor () -> Void
    @State private var isOpen = false
    @ScaledMetric(relativeTo: .subheadline) private var fontSize: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) private var markSize: CGFloat = 20

    private var choices: [SearchPlace] {
        guard let chosen, !places.contains(chosen) else { return places }
        return places + [chosen]
    }
    /// The chosen place as the results have it now, with its mark.
    private var current: SearchPlace? { chosen.flatMap { chosen in choices.first { $0 == chosen } } }
    private var title: String { current?.name ?? String(localized: "All sources") }

    var body: some View {
        Button {
            opens()
            isOpen = true
        } label: {
            HStack(spacing: 6) {
                if let provider = current?.provider {
                    SongProviderIcon(provider: provider, size: markSize)
                }
                Text(verbatim: title)
                    .font(.system(size: fontSize, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 13)
            .frame(minHeight: 40)
            .background(Color(.secondarySystemBackground), in: .capsule)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Source")
        .accessibilityValue(title)
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            SearchPlaceList(places: choices, chosen: chosen) { place in
                chosen = place
                isOpen = false
            }
        }
    }
}

/// The places to choose from: the mark, the name, and the checkmark at the end of the chosen row. A system menu puts
/// its checkmarks in a column before the marks, which leaves that edge empty on every other row.
private struct SearchPlaceList: View {
    let places: [SearchPlace]
    let chosen: SearchPlace?
    let choose: @MainActor (SearchPlace?) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Names on more than one line, at large text sizes, make the list higher than its rows' least.
    @State private var measuredHeight: CGFloat?

    private static let markSize: CGFloat = 28
    private static let spacing: CGFloat = 12
    private static let checkmarkWidth: CGFloat = 20
    private static let margin: CGFloat = 16
    private static let rowHeight: CGFloat = 44
    private static let edge: CGFloat = 8

    private static var everywhere: String { String(localized: "All sources") }

    /// As wide as the longest name needs, known before the list opens so that it opens at its size.
    private var width: CGFloat {
        let size = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: size)
        let longest =
            (places.map(\.name) + [Self.everywhere])
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }.max() ?? 0
        return min(
            330, longest + 1 + Self.markSize + Self.checkmarkWidth + 2 * (Self.spacing + Self.margin))
    }

    var body: some View {
        let height = measuredHeight ?? CGFloat(places.count + 1) * Self.rowHeight + 2 * Self.edge
        ScrollView {
            VStack(spacing: 0) {
                row(Self.everywhere, isChosen: chosen == nil, choice: nil) {
                    symbol("square.grid.2x2.fill")
                }
                ForEach(places) { place in
                    row(place.name, isChosen: place == chosen, choice: place) {
                        // Without a mark of its own a place still fills the column, or its name would stand out of line.
                        if place.isLibrary, place.provider == nil {
                            symbol("books.vertical.fill")
                        } else {
                            SongProviderIcon(
                                provider: place.provider
                                    ?? AllstarrProvider(id: place.id, name: place.name, iconURL: nil),
                                size: Self.markSize)
                        }
                    }
                }
            }
            .padding(.vertical, Self.edge)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                measuredHeight = $0
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width)
        .frame(idealHeight: height, maxHeight: height)
        .presentationSizing(.fitted)
        .presentationCompactAdaptation(.popover)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: Self.markSize * 0.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func row(
        _ name: String, isChosen: Bool, choice: SearchPlace?, @ViewBuilder mark: () -> some View
    ) -> some View {
        Button {
            choose(choice)
        } label: {
            HStack(spacing: Self.spacing) {
                mark()
                    .frame(width: Self.markSize, height: Self.markSize)
                    .accessibilityHidden(true)
                Text(verbatim: name)
                    .font(.body)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .frame(width: Self.checkmarkWidth)
                    .opacity(isChosen ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Self.margin)
            .frame(minHeight: Self.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// What stands under narrowed results: that nothing is left, and a search of its own for all the words.
struct SearchNarrowedFooter: View {
    let query: String
    let narrowing: SearchNarrowing
    /// The narrowing left none of the results the tab has.
    let isEmpty: Bool
    /// Only the phone's own songs are searched.
    let isOffline: Bool
    let searchEverywhere: @MainActor (String) -> Void
    @Environment(\.pageMargin) private var pageMargin

    private var everything: String {
        "\(query) \(narrowing.words.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    var body: some View {
        VStack(spacing: 0) {
            if isEmpty {
                ContentUnavailableView {
                    Label(
                        narrowing.hasWords
                            ? String(localized: "Nothing here with that") : String(localized: "Nothing from here"),
                        systemImage: "line.3.horizontal.decrease")
                } description: {
                    if narrowing.hasWords {
                        Text("The filter only looks through what this search found.")
                    } else {
                        Text("Choose another source.")
                    }
                }
            }
            // A link names one thing; with words behind it, it would be no link any more.
            if narrowing.hasWords, !searchIsLink(query) {
                Button {
                    searchEverywhere(everything)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .accessibilityHidden(true)
                        Text(
                            isOffline
                                ? String(localized: "Search for “\(everything)”")
                                : String(localized: "Search everywhere for “\(everything)”")
                        )
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 56)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
                    .contentShape(.rect(cornerRadius: SongbirdRadius.card))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, pageMargin)
                .padding(.top, 16)
            }
        }
    }
}
