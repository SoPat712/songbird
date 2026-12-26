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
                SearchPlaceMenu(places: places, chosen: $narrowing.place)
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
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.displayScale) private var displayScale
    /// The marks as pictures: a menu draws no views of the app's.
    @State private var marks: [String: UIImage] = [:]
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
        let choices = choices
        Menu {
            // Buttons instead of a picker: a menu keeps a column for a picker's checkmark beside the column of the
            // marks, which left a wide empty edge. The checkmark takes the chosen row's mark's place, as in the
            // album's list of sources.
            Button {
                chosen = nil
            } label: {
                Label("All sources", systemImage: chosen == nil ? "checkmark" : "square.grid.2x2")
            }
            .id(chosen == nil)
            ForEach(choices.map { MarkedPlace(place: $0, mark: marks[$0.id], isChosen: $0 == chosen) }) { choice in
                Button {
                    chosen = choice.place
                } label: {
                    if choice.isChosen {
                        Label(choice.place.name, systemImage: "checkmark")
                    } else if let mark = choice.mark {
                        Label {
                            Text(verbatim: choice.place.name)
                        } icon: {
                            Image(uiImage: mark)
                        }
                    } else {
                        Text(verbatim: choice.place.name)
                    }
                }
            }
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
        .tint(nil)
        .accessibilityLabel("Source")
        .accessibilityValue(title)
        .task(id: MarksRequest(places: choices.map(\.id), generation: factsStore?.generation)) {
            for place in choices {
                guard let provider = place.provider, let mark = await mark(of: provider) else { continue }
                guard !Task.isCancelled else { return }
                marks[place.id] = mark
            }
        }
    }

    /// A row of the menu. With its mark, or as the chosen one, it is another row: the menu keeps the rows it knows as
    /// they are, and marks that came after it was made never showed.
    private struct MarkedPlace: Identifiable {
        let place: SearchPlace
        let mark: UIImage?
        let isChosen: Bool
        var id: String { isChosen ? "\(place.id) chosen" : mark == nil ? place.id : "\(place.id) marked" }
    }

    private struct MarksRequest: Hashable {
        let places: [String]
        let generation: UUID?
    }

    /// A service's mark at a menu's size: its one-color glyph, which takes the menu's own color, or on servers without
    /// glyphs its colored icon, on the plate that `SongProviderIcon` gives it.
    private func mark(of provider: AllstarrProvider) async -> UIImage? {
        guard let factsStore else { return nil }
        let side: CGFloat = 20
        let pixels = Int((side * displayScale).rounded(.up))
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        let renderer = UIGraphicsImageRenderer(size: square.size)
        if provider.glyphURL != nil,
            let key = factsStore.providerIconCacheKey(provider, glyph: true, pixelSize: pixels),
            let glyph = await SongProviderIconCache.shared.image(
                for: key, glyph: true, pixelSize: pixels,
                load: { await factsStore.providerIcon(provider, glyph: true, pixelSize: pixels) })
        {
            return renderer.image { _ in glyph.draw(in: square.fitting(glyph.size)) }
                .withRenderingMode(.alwaysTemplate)
        }
        guard let key = factsStore.providerIconCacheKey(provider, glyph: false, pixelSize: pixels),
            let icon = await SongProviderIconCache.shared.image(
                for: key, pixelSize: pixels, load: { await factsStore.providerIcon(provider) })
        else { return nil }
        let fillsPlate = SongProviderIconCache.shared.fillsItsSquare(icon, key: key)
        return renderer.image { _ in
            UIBezierPath(roundedRect: square, cornerRadius: side * 0.225).addClip()
            if !fillsPlate {
                UIColor.white.setFill()
                UIRectFill(square)
            }
            let inset = fillsPlate ? 0 : side * 0.15
            icon.draw(in: square.insetBy(dx: inset, dy: inset).fitting(icon.size))
        }
        .withRenderingMode(.alwaysOriginal)
    }
}

extension CGRect {
    /// The largest rectangle of the size's shape that fits in the middle of this one.
    fileprivate func fitting(_ size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return self }
        let scale = min(width / size.width, height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: midX - fitted.width / 2, y: midY - fitted.height / 2, width: fitted.width, height: fitted.height)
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
