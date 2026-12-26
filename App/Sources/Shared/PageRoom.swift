import DesignSystem
import Observation
import SwiftUI

extension SongbirdMotion {
    /// The sidebar opening or closing, and everything beside it making room or taking it.
    static let sidebar = Animation.smooth(duration: 0.45)
}

extension EnvironmentValues {
    /// What a page leaves free at its foot, above the home indicator, for the player's bar over it: 0 without the bar.
    /// The tabs' own safe area says nothing of the bar to the pages in them, and it covered every list's last row.
    @Entry var playerBarRoom: CGFloat = 0
}

/// Where a page lies in its window, as `measuresWidePage` finds it.
struct PagePlace: Equatable, Sendable {
    /// What the sidebar covers at the page's leading edge; the page goes on under it.
    var sidebarWidth: CGFloat
    /// What is left of the window beside the sidebar, to the point: `page` counts in steps.
    var width: CGFloat
    var page: WidePage
}

/// The room a window's pages have beside its sidebar: one for each window, handed to the tabs alone. The page on
/// screen tells it, inside the animation it moves with itself, so whatever else is laid out by it (the player's bar over
/// the pages) starts, moves and arrives together with the page.
@MainActor
@Observable
final class PageRoom {
    /// Unknown until a page has said.
    enum Sidebar: Equatable, Sendable {
        case unknown, away, out
    }

    /// How much of its room the page gives up to the sidebar: 0 while the tabs are in the bar at the top, and also where
    /// the sidebar lies over the page.
    private(set) var sidebarWidth: CGFloat = 0
    /// The sidebar's own state: out is beside the page or, in a window taller than wide, over it.
    private(set) var sidebar = Sidebar.unknown
    /// How wide the sidebar is, as it finds itself. Until it was out once, what the system gives it.
    private var sidebarSpan: CGFloat = 280
    /// The page last on screen, which the next one starts from: its first frame is then already the right one. A tab
    /// that isn't showing keeps the size it had when it was, and says nothing here.
    @ObservationIgnored private(set) var lastPage: WidePage?
    @ObservationIgnored private let opened = ContinuousClock.now

    /// What the sidebar covers of the window at its leading edge, whether the page makes room for it or lies under it.
    var coveredWidth: CGFloat { max(sidebarWidth, sidebar == .out ? sidebarSpan : 0) }

    /// The window has been open long enough to have its layout: a sidebar that appears before that was there all along.
    var isSettled: Bool { opened.duration(to: .now) > .seconds(1.5) }

    func note(_ place: PagePlace) {
        lastPage = place.page
        if sidebarWidth != place.sidebarWidth { sidebarWidth = place.sidebarWidth }
    }

    func note(sidebarIsOut: Bool) {
        let state = sidebarIsOut ? Sidebar.out : .away
        if sidebar != state { sidebar = state }
    }

    func note(sidebarSpan: CGFloat) {
        if (180...420).contains(sidebarSpan), self.sidebarSpan != sidebarSpan { self.sidebarSpan = sidebarSpan }
    }
}
