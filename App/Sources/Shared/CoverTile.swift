import DesignSystem
import SongbirdModels
import SwiftUI

/// One thing on a page of covers: its picture with the words under it, or beside it as the app's other rows
/// (`OpeningRowLabel`). It is one view for all layouts, so a change of layout moves the picture to its new place and
/// keeps it on screen, where a second view would load it anew.
struct CoverTile<Picture: View>: View {
    let title: String
    let subtitle: String
    /// What stays of the second line where all of it doesn't fit, such as an album's artist without the year.
    let shortSubtitle: String
    var isRound = false
    let layout: CoverLayout
    /// The picture for a corner size.
    @ViewBuilder let picture: (CGFloat) -> Picture
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.widePage) private var widePage
    @ScaledMetric(relativeTo: .body) private var rowTitleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var largeTitleSize: CGFloat = 15

    private var isRow: Bool { layout == .list }
    private var arrangement: AnyLayout {
        if isRow { return AnyLayout(HStackLayout(spacing: 12)) }
        return AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
    }

    var body: some View {
        arrangement {
            picture(isRound ? 0 : isRow ? SongbirdRadius.coverRow : SongbirdRadius.cover)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(isRound ? AnyShape(.circle) : AnyShape(.rect))
                .frame(width: isRow ? 48 : nil, height: isRow ? 48 : nil)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(.primary)
                    .lineLimit(wraps ? nil : 1)
                if !subtitle.isEmpty {
                    secondLine
                        .font(isRow || layout == .large ? .footnote : layout == .medium ? .caption : .caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // While the sidebar moves, the words break into their new lines at once and go with the cover. Each line went
            // its own way to its new place.
            .transaction(value: widePage?.contentWidth) { $0.animation = nil }
            .geometryGroup()
            .frame(maxWidth: .infinity, alignment: .leading)
            if isRow { RowChevron() }
        }
        .padding(.vertical, isRow ? 6 : 0)
        .frame(maxWidth: .infinity, minHeight: isRow ? 60 : nil, alignment: isRow ? .leading : .topLeading)
        .contentShape(.rect)
        .overlay(alignment: .bottom) {
            if isRow {
                Rectangle()
                    .fill(Color(.separator))
                    .frame(height: 0.5)
                    .padding(.leading, 60)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Three and four across have room for one line each, unless the text is so large that fewer covers share a row.
    private var wraps: Bool { isRow || layout == .large || dynamicTypeSize.isAccessibilitySize }

    private var titleFont: Font {
        switch layout {
        case .list: return .system(size: rowTitleSize, weight: .medium)
        case .large:
            if usesTabletLayout { return .subheadline.weight(.semibold) }
            return .system(size: largeTitleSize, weight: .semibold)
        case .medium: return .footnote.weight(.semibold)
        case .small: return .caption.weight(.semibold)
        }
    }

    @ViewBuilder private var secondLine: some View {
        if wraps {
            Text(subtitle.breakingAfterDots)
        } else if layout == .small {
            Text(shortSubtitle).lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                Text(subtitle).lineLimit(1)
                Text(shortSubtitle).lineLimit(1)
            }
        }
    }
}

/// The covers of a page with a View button. One grid for every layout, so that a change of layout moves what is in it
/// and builds nothing anew; its list has the columns of `OpeningRows`.
struct CoverGrid<Content: View>: View {
    let layout: CoverLayout
    /// Between the page's margins.
    let width: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
        guard layout == .list, let widePage else {
            return layout.columns(width: width, isAccessibilitySize: isAccessibilitySize)
        }
        let count = WidePage.openingRowColumns(
            in: widePage.contentWidth, spacing: widePage.margin, isAccessibilitySize: isAccessibilitySize)
        return Array(repeating: GridItem(.flexible(), spacing: widePage.margin, alignment: .top), count: count)
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: layout.rowSpacing) { content }
            .scrollTargetLayout()
    }
}

extension View {
    /// Covers the picture of something that is being opened with the dots, as on Home's and For You's cards.
    func coverLoading(_ isLoading: Bool) -> some View {
        modifier(CoverLoading(isLoading: isLoading))
    }
}

private struct CoverLoading: ViewModifier {
    let isLoading: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if isLoading {
                    ZStack {
                        Color(.secondarySystemBackground)
                        LoadingDots(size: .small)
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoading)
    }
}

/// The one button of a page of covers: its symbol is the page's layout, its menu holds the four layouts side by side
/// and under them how the page is sorted or what it shows.
struct CoverLayoutMenu<Choices: View>: View {
    let title: LocalizedStringKey
    @Binding var layout: CoverLayout
    /// The sorting or the filter in use, for VoiceOver.
    let currentChoice: String?
    let choices: Choices
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        _ title: LocalizedStringKey, layout: Binding<CoverLayout>, currentChoice: String? = nil,
        @ViewBuilder choices: () -> Choices = { EmptyView() }
    ) {
        self.title = title
        _layout = layout
        self.currentChoice = currentChoice
        self.choices = choices()
    }

    var body: some View {
        let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
        let drawn = layout.drawn(isAccessibilitySize: isAccessibilitySize)
        Menu {
            Picker("View", selection: Binding(get: { drawn }, set: { layout = $0 })) {
                ForEach(CoverLayout.choices(isAccessibilitySize: isAccessibilitySize), id: \.self) { choice in
                    Label {
                        Text(choice.title)
                    } icon: {
                        Image(uiImage: choice.namedSymbol)
                    }
                    .tag(choice)
                }
            }
            .pickerStyle(.palette)
            choices
        } label: {
            Image(systemName: drawn.symbol)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue([drawn.title, currentChoice].compactMap(\.self).joined(separator: ", "))
    }
}

extension CoverLayout {
    /// The symbol, drawn as a plain picture under the layout's name. A row of symbols in a menu is read out by the
    /// system's names for them and not by the labels': "Small Grid" was the layout in between.
    @MainActor fileprivate var namedSymbol: UIImage {
        let look = UIImage.SymbolConfiguration(textStyle: .body)
        guard let symbol = UIImage(systemName: symbol, withConfiguration: look) else { return UIImage() }
        let image = UIGraphicsImageRenderer(size: symbol.size).image { _ in symbol.draw(at: .zero) }
            .withRenderingMode(.alwaysTemplate)
        image.accessibilityLabel = title
        return image
    }
}

/// The choices under the layouts, with their heading: "Sort by" or "Show".
struct CoverMenuChoices<Choice: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Choice
    let choices: [Choice]
    let name: (Choice) -> String

    var body: some View {
        // Toggles, because a menu leaves the heading out over a picker, whether it is the picker's own title or the
        // section's.
        Section(title) {
            ForEach(choices, id: \.self) { choice in
                Toggle(name(choice), isOn: Binding(get: { selection == choice }, set: { _ in selection = choice }))
            }
        }
    }
}

/// Which covers are on screen. A plain object, so that noting them while the page scrolls draws nothing again.
@MainActor
final class CoverPlace {
    var visible: Set<String> = []
    /// The cover the last change of layout kept at the top, until a finger scrolls the page. Choosing anew each time
    /// took the row half hidden at the top, and trying the layouts one after the other crept up the page.
    var kept: String?

    /// Scrolls a cover to the top, and again once the rows around it are laid out. Under headings a page only estimates
    /// where a cover lies until then, and Artists ended up a dozen names away.
    func bring(_ cover: String, to scroll: ScrollViewProxy) {
        scroll.scrollTo(cover, anchor: .top)
        Task {
            for _ in 0..<3 {
                try? await Task.sleep(for: .milliseconds(17))
                guard kept == cover else { return }
                scroll.scrollTo(cover, anchor: .top)
            }
        }
    }
}

extension View {
    /// Keeps the first cover on screen where it is when the layout or the number of columns changes: the same distance
    /// down the page is another part of the list once twice as many covers share a row. The covers' stack is a
    /// `scrollTargetLayout`.
    /// - Parameter hasSections: the page's covers stand under headings in one stack and say themselves whether they are
    ///   on screen (`tellsCoverPlace`). There the system's own answer keeps covers of a heading left long ago.
    func keepsCoverPlace(
        _ place: CoverPlace, layout: CoverLayout, hasSections: Bool = false,
        ids: @escaping @MainActor () -> [String], scroll: ScrollViewProxy
    ) -> some View {
        modifier(CoverPlaceKeeping(place: place, layout: layout, hasSections: hasSections, ids: ids, scroll: scroll))
    }

    /// Notes for a cover's page whether the cover is on screen, where the page has sections.
    func tellsCoverPlace(_ place: CoverPlace, id: String) -> some View {
        onScrollVisibilityChange(threshold: 0.5) { isVisible in
            if isVisible { place.visible.insert(id) } else { place.visible.remove(id) }
        }
        .onDisappear { place.visible.remove(id) }
    }
}

private struct CoverPlaceKeeping: ViewModifier {
    let place: CoverPlace
    let layout: CoverLayout
    let hasSections: Bool
    let ids: @MainActor () -> [String]
    let scroll: ScrollViewProxy
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// On a wide page, which the sidebar makes narrower.
    private var columnCount: Int? {
        guard let widePage else { return nil }
        let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
        guard layout == .list else {
            return layout.columnCount(width: widePage.contentWidth, isAccessibilitySize: isAccessibilitySize)
        }
        return WidePage.openingRowColumns(
            in: widePage.contentWidth, spacing: widePage.margin, isAccessibilitySize: isAccessibilitySize)
    }

    func body(content: Content) -> some View {
        content
            .onScrollTargetVisibilityChange(idType: String.self) { if !hasSections { place.visible = Set($0) } }
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting { place.kept = nil }
            }
            .onChange(of: layout) { keepPlace() }
            .onChange(of: columnCount) { keepPlace() }
            // The covers of each row that changes its length crossed the whole page to the next one.
            .dissolves(between: columnCount)
    }

    private func keepPlace() {
        // Another order can have moved it off the screen, and then it says nothing about the place.
        if let kept = place.kept, place.visible.contains(kept) {
            place.bring(kept, to: scroll)
            return
        }
        let ids = ids()
        // With the page's first covers on screen it is at its top and stays there.
        guard let first = ids.firstIndex(where: place.visible.contains), first >= 4 else { return }
        place.kept = ids[first]
        place.bring(ids[first], to: scroll)
    }
}
