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
        .modifier(SearchRowUnderTabs())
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
                        .frame(minWidth: 44, minHeight: SearchRowUnderTabs.reach)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the filter")
                .padding(.vertical, (SearchRowUnderTabs.height - SearchRowUnderTabs.reach) / 2)
            }
        }
        .font(.subheadline)
        .padding(.leading, 13)
        .frame(minHeight: SearchRowUnderTabs.height)
        .background(Color(.secondarySystemBackground), in: .capsule)
        .frame(minHeight: SearchRowUnderTabs.reach)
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
            // Says which services a list left out, when someone misses one in it.
            searchLog.notice("sources listed: \(choices.map(\.name).joined(separator: ", "))")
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
            .frame(minHeight: SearchRowUnderTabs.height)
            .background(Color(.secondarySystemBackground), in: .capsule)
            .frame(minHeight: SearchRowUnderTabs.reach)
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

/// The places to choose from, with every place's mark.
private struct SearchPlaceList: View {
    let places: [SearchPlace]
    let chosen: SearchPlace?
    let choose: @MainActor (SearchPlace?) -> Void

    private static var everywhere: String { String(localized: "All sources") }

    var body: some View {
        MarkedChoiceList(
            names: places.map(\.name) + [Self.everywhere],
            usualHeight: CGFloat(places.count + 1) * MarkedChoice.rowHeight
        ) {
            MarkedChoiceRow(name: Self.everywhere, isChosen: chosen == nil) {
                choose(nil)
            } mark: {
                MarkedChoice.symbol("square.grid.2x2.fill")
            }
            ForEach(places) { place in
                MarkedChoiceRow(name: place.name, isChosen: place == chosen) {
                    choose(place)
                } mark: {
                    // Without a mark of its own a place still fills the column, or its name would stand out of line.
                    if place.isLibrary, place.provider == nil {
                        MarkedChoice.symbol("books.vertical.fill")
                    } else {
                        SongProviderIcon(
                            provider: place.provider
                                ?? AllstarrProvider(
                                    id: place.id, name: place.name, iconURL: nil, isNamedByServer: false),
                            size: MarkedChoice.markSize)
                    }
                }
            }
        }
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
