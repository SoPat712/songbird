import DesignSystem
import SwiftUI

extension EnvironmentValues {
    /// What `measuresWidePage` found, whichever layout the page is in; nil in what isn't a page of the tabs.
    @Entry fileprivate var measuredWidePage: WidePage?

    /// The room of a page in the tablet's wide layout. Nil on phones, in an iPad's narrow windows, and in a sheet that
    /// shows a page's parts at its own width: those keep the phone's layout.
    var widePage: WidePage? {
        usesTabletLayout ? measuredWidePage : nil
    }

    /// The page's width to the point, for what has to end exactly at its margin.
    @Entry fileprivate var measuredPageWidth: CGFloat?

    /// That width in the tablet's wide layout, once the page has been measured. It changes in one step with `widePage`,
    /// where a view that measured itself would follow a moment later and outside the page's own animation.
    var widePageWidth: CGFloat? {
        usesTabletLayout ? measuredPageWidth : nil
    }

    /// The space at both sides of a page's content.
    var pageMargin: CGFloat { widePage?.margin ?? SongbirdSpacing.page }

    /// The width of a song's row where it isn't the page's whole width: in one of two columns, or beside a cover.
    @Entry fileprivate var narrowedSongRow: CGFloat?

    /// The width a song's row has on a wide page, which decides what goes in columns of its own; nil on a phone's
    /// page, where everything stands in two lines.
    var wideSongRow: CGFloat? {
        widePage.map { narrowedSongRow ?? $0.contentWidth }
    }
}

extension View {
    /// Tells a page and everything in it how much room it has (`EnvironmentValues.widePage`). Measured here once for
    /// every page: a list that measured itself would lay out again with each point of a window being resized.
    func measuresWidePage() -> some View {
        modifier(WidePageMeasuring())
    }

    /// Keeps the phone's layout for a page shown in a sheet, which inherits the measures of the page under it.
    func keepsPhoneLayout() -> some View {
        environment(\.measuredWidePage, nil).environment(\.measuredPageWidth, nil)
    }

    /// The width of the song rows inside, for a list that doesn't have the whole page.
    func songRowWidth(_ width: CGFloat?) -> some View {
        environment(\.narrowedSongRow, width)
    }

    /// A list's side margins. On a phone the end is left to the rows, whose … button reaches toward the screen's edge
    /// (`songRowEnd`); on a wide page the rows end at the same line as the headings.
    func songListMargins() -> some View {
        modifier(SongListMargins())
    }

    /// Keeps a page's Play and Shuffle at the left margin of a wide page, no wider than `WidePage.widestButtons`.
    func wideButtons() -> some View {
        modifier(WideButtons())
    }

    /// The phone's own space after a row's … button; none on a wide page, where the list has a margin.
    func songRowEnd(_ phone: CGFloat) -> some View {
        modifier(SongRowEnd(phone: phone))
    }
}

private struct WidePageMeasuring: ViewModifier {
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PageRoom.self) private var room: PageRoom?
    @Environment(\.playerBarRoom) private var playerBarRoom
    @State private var place: PagePlace?
    @State private var presence = PagePresence()
    @State private var isFadedOut = false

    func body(content: Content) -> some View {
        let isPadDevice = isPadDevice
        // The system moves the sidebar over some frames, but tells the page beside it its new room at once, and the
        // page jumped there. So the page doesn't follow that itself: it reaches under the sidebar at all times and
        // keeps clear of it by a width of its own, which changes together with everything else measured here, in one
        // animation (`move`). Until it has been measured it goes by the system's.
        let sidebarWidth = PageSlide.isOff ? nil : place?.sidebarWidth
        content
            .environment(\.measuredWidePage, isPadDevice ? place?.page ?? room?.lastPage ?? .standard : nil)
            .environment(\.measuredPageWidth, isPadDevice ? place?.width : nil)
            // The room the page is given, whatever its content takes. A page that scrolls is as wide as what is in it,
            // and that is laid out by this very number: a row a little too wide changed the number, which changed the
            // row, and so on without end.
            .frame(
                minWidth: isPadDevice ? 0 : nil, maxWidth: isPadDevice ? .infinity : nil,
                minHeight: isPadDevice ? 0 : nil, maxHeight: isPadDevice ? .infinity : nil, alignment: .topLeading
            )
            #if DEBUG
        .overlay(alignment: .top) { if isPadDevice, DebugSidebarSwitch.isRequested { DebugPageEdge() } }
            #endif
            .opacity(isFadedOut ? 0 : 1)
            .safeAreaPadding(.leading, sidebarWidth ?? 0)
            .safeAreaPadding(.bottom, playerBarRoom)
            .ignoresSafeArea(.container, edges: sidebarWidth == nil ? [] : .leading)
            .onGeometryChange(for: PagePlace?.self) { geometry in
                guard isPadDevice, geometry.size.width > 0 else { return nil }
                let insets = geometry.safeAreaInsets
                return PagePlace(
                    sidebarWidth: insets.leading, width: geometry.size.width,
                    page: WidePage(
                        width: geometry.size.width, height: geometry.size.height + insets.top + insets.bottom))
            } action: { measured in
                if let measured { move(to: measured) }
            }
            .background {
                if isPadDevice {
                    PagePresenceProbe(presence: presence) { changed(isOnScreen: $0) }
                }
            }
            // A step later than the new layout: set in the same one, the page would never have been faded out.
            .onChange(of: isFadedOut) {
                if isFadedOut { withAnimation(SongbirdMotion.quickOut) { isFadedOut = false } }
            }
    }

    private func changed(isOnScreen: Bool) {
        guard isOnScreen else {
            presence.freshPlace = nil
            return
        }
        // A page can be measured before it comes on screen, and tells it now.
        if let place = presence.freshPlace {
            room?.note(place)
            return
        }
        // Otherwise it holds the room it had when it was left. If that has changed since, it is measured in a moment; if
        // not, nothing is, and the page is where it was.
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard presence.isOnScreen, presence.freshPlace == nil, let place else { return }
            presence.freshPlace = place
            room?.note(place)
        }
    }

    private func move(to new: PagePlace) {
        let old = presence.freshPlace
        presence.freshPlace = new
        // Only the sidebar's own opening and closing: a window that is turned or resized has another width in all, a tab
        // shown again after the sidebar moved without it is late, not moving, and a window just opened is still finding
        // its layout.
        let slides =
            !PageSlide.isOff && presence.isOnScreen && room?.isSettled == true
            && old.map {
                $0.sidebarWidth != new.sidebarWidth
                    && abs($0.sidebarWidth + $0.width - new.sidebarWidth - new.width) < 1
            } == true
        guard slides else {
            place = new
            if presence.isOnScreen { room?.note(new) }
            return
        }
        guard !reduceMotion else {
            place = new
            tell(new)
            isFadedOut = true
            return
        }
        withAnimation(SongbirdMotion.sidebar) {
            place = new
            tell(new)
        }
    }

    /// The bar over the page starts with it, whichever of the two the system tells first.
    private func tell(_ place: PagePlace) {
        room?.note(place)
        room?.note(sidebarIsOut: place.sidebarWidth > 0)
    }
}

/// For comparing on a device: `-SongbirdDebugSkip pageSlide` lets a page jump to its new room as it did.
private enum PageSlide {
    static let isOff = NowPlayingDebugSkip.skips("pageSlide")
}

private struct SongListMargins: ViewModifier {
    @Environment(\.widePage) private var widePage

    func body(content: Content) -> some View {
        content
            .padding(.leading, widePage?.margin ?? SongbirdSpacing.page)
            .padding(.trailing, widePage?.margin ?? 0)
    }
}

private struct WideButtons: ViewModifier {
    @Environment(\.widePage) private var widePage

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: widePage == nil ? .infinity : WidePage.widestButtons, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SongRowEnd: ViewModifier {
    let phone: CGFloat
    @Environment(\.wideSongRow) private var wideSongRow

    func body(content: Content) -> some View {
        content.padding(.trailing, wideSongRow == nil ? phone : 0)
    }
}

/// A list of rows that open something (playlists, artists, mixes): one under the other on a phone, and side by
/// side in two or three columns on a wide page, read across. Built as they come into view in both.
struct OpeningRows<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let widePage {
            let columns = WidePage.openingRowColumns(
                in: widePage.contentWidth, spacing: widePage.margin,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: widePage.margin, alignment: .top), count: columns),
                alignment: .leading, spacing: 0
            ) { content }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) { content }
        }
    }
}

/// A short list of songs on a page of other things: one column on a phone, two side by side where a wide page has the
/// room, read down the first and then the second. It brings its own margins (`songListMargins`).
struct SongColumns<Item, ID: Hashable, Row: View>: View {
    private typealias Numbered = (offset: Int, element: Item)

    let items: [Item]
    let id: KeyPath<Item, ID>
    /// The list's width, where it isn't the whole page.
    var width: CGFloat?
    /// Whether one column is built as it comes into view. A handful of rows can be built at once.
    var isLazy = true
    @ViewBuilder let row: (_ index: Int, _ item: Item) -> Row
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let available = width ?? widePage?.contentWidth ?? 0
        let columns = WidePage.songColumns(in: available, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        let items: [Numbered] = items.enumerated().map { ($0.offset, $0.element) }
        let numberedID = (\Numbered.element).appending(path: id)
        let rows = ForEach(items, id: numberedID) { row($0.offset, $0.element) }
        if let widePage, columns > 1, NowPlayingDebugSkip.skips("oneLayout") {
            HStack(alignment: .top, spacing: widePage.songColumnGap) {
                ForEach(WidePage.columnRanges(count: items.count, columns: columns), id: \.lowerBound) { range in
                    VStack(spacing: 0) {
                        ForEach(items[range], id: numberedID) { row($0.offset, $0.element) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .songRowWidth(WidePage.columnWidth(in: available, columns: columns, spacing: widePage.songColumnGap))
            .songListMargins()
        } else if let widePage, columns > 1 || (!isLazy && !NowPlayingDebugSkip.skips("oneLayout")) {
            SongColumnsLayout(columns: columns, gap: widePage.songColumnGap) { rows }
                .songRowWidth(WidePage.columnWidth(in: available, columns: columns, spacing: widePage.songColumnGap))
                .songListMargins()
        } else {
            Group {
                if isLazy { LazyVStack(spacing: 0) { rows } } else { VStack(spacing: 0) { rows } }
            }
            .songRowWidth(widePage == nil ? nil : available)
            .songListMargins()
        }
    }
}

/// Rows down one column and then the next. In stacks of their own the rows were made anew whenever the page got another
/// number of columns, as when the sidebar opens; in one layout each goes from its old place to its new one.
private struct SongColumnsLayout: Layout {
    let columns: Int
    let gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let row = ProposedViewSize(width: WidePage.columnWidth(in: width, columns: columns, spacing: gap), height: nil)
        let heights = WidePage.columnRanges(count: subviews.count, columns: columns).map { range in
            subviews[range].reduce(0) { $0 + $1.sizeThatFits(row).height }
        }
        return CGSize(width: width, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = WidePage.columnWidth(in: bounds.width, columns: columns, spacing: gap)
        let row = ProposedViewSize(width: width, height: nil)
        for (column, range) in WidePage.columnRanges(count: subviews.count, columns: columns).enumerated() {
            var y = bounds.minY
            for subview in subviews[range] {
                subview.place(at: CGPoint(x: bounds.minX + CGFloat(column) * (width + gap), y: y), proposal: row)
                y += subview.sizeThatFits(row).height
            }
        }
    }
}

extension SongColumns where Item: Identifiable, ID == Item.ID {
    init(
        items: [Item], width: CGFloat? = nil, isLazy: Bool = true,
        @ViewBuilder row: @escaping (_ index: Int, _ item: Item) -> Row
    ) {
        self.init(items: items, id: \.id, width: width, isLazy: isLazy, row: row)
    }
}
