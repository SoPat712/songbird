import CoreGraphics
import Foundation

/// How much of the phone's player the lyrics or Up next take.
enum NowPlayingStageSize: Int, CaseIterable, Comparable, Sendable {
    /// The lyrics or Up next beside the big cover.
    case half
    /// The lyrics or Up next have the page, with a small cover beside the name.
    case full

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var larger: Self { .full }
    var smaller: Self { .half }
}

/// What the phone's player shows with its cover, and how large, from what was asked for.
///
/// Upright, Up next always has the page: beside the big cover there was room for two songs. So the big cover has the
/// lyrics under it, or for a song without any the words that say so. Up next shows only when it was asked for: coming by
/// itself in place of lyrics a song doesn't have, it looked chosen, and its button had nothing to go back to.
struct NowPlayingStagePage: Equatable, Sendable {
    enum Request: CaseIterable, Sendable {
        case lyrics, queue
        /// The big cover, from a server that has no lyrics.
        case cover
    }

    let showsQueue: Bool
    let size: NowPlayingStageSize

    /// `isFull` is what the listener chose last, for the way the phone is held.
    init(_ request: Request, isSideways: Bool, isFull: Bool, hasLyrics: Bool) {
        let showsLyrics = request == .lyrics && hasLyrics
        if isSideways {
            // A server without lyrics has nothing else to put beside the cover.
            showsQueue = request != .lyrics
            size = isFull && (showsQueue || showsLyrics) ? .full : .half
        } else {
            showsQueue = request == .queue
            size = showsQueue || (showsLyrics && isFull) ? .full : .half
        }
    }
}

/// Where the pieces sit when the phone lies sideways.
struct NowPlayingSidewaysLayout: Equatable, Codable, Sendable {
    enum Place: String, Codable, Sendable {
        case aboveLyrics, belowLyrics, underCover, onCover, hidden
    }

    static let balanced = Self()
    static let sidePanel = Self(
        coverShare: 0.79, name: .underCover, controls: .underCover, smallButtons: .hidden)
    /// On an iPad, controls under the lyrics lie in a bar along the page's lower edge, with the name and the small
    /// buttons, whether the big cover is there or not.
    static let tablet = Self(coverShare: 0.9, controls: .belowLyrics)
    static let tabletSidePanel = Self(
        coverShare: 0.8, name: .underCover, controls: .underCover, smallButtons: .underCover)

    var coverIsLeading = true
    /// The width of the cover's column as a share of the tallest cover the page has room for. The cover fills it, unless
    /// what sits under it takes some of the height.
    var coverShare: CGFloat = 0.96
    /// The words' size against the usual one.
    var lyricsSize: CGFloat = 1
    var name = Place.aboveLyrics
    var controls = Place.onCover
    var smallButtons = Place.belowLyrics
}

extension NowPlayingSidewaysLayout {
    /// Reads what it can: a field that is missing or no longer known takes its usual value, and the rest stays as the
    /// listener left it.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        coverIsLeading = (try? values.decode(Bool.self, forKey: .coverIsLeading)) ?? coverIsLeading
        coverShare = (try? values.decode(CGFloat.self, forKey: .coverShare)) ?? coverShare
        lyricsSize = (try? values.decode(CGFloat.self, forKey: .lyricsSize)) ?? lyricsSize
        name = (try? values.decode(Place.self, forKey: .name)) ?? name
        controls = (try? values.decode(Place.self, forKey: .controls)) ?? controls
        smallButtons = (try? values.decode(Place.self, forKey: .smallButtons)) ?? smallButtons
    }
}

/// Arrangements to start from.
enum NowPlayingReadyLayout: CaseIterable, Sendable {
    /// The buttons on the cover, or in an iPad's bar.
    case balanced
    /// The name and the buttons under a smaller cover, and the words with the rest of the page.
    case sidePanel

    func layout(isTablet: Bool) -> NowPlayingSidewaysLayout {
        switch self {
        case .balanced: isTablet ? .tablet : .balanced
        case .sidePanel: isTablet ? .tabletSidePanel : .sidePanel
        }
    }
}

/// The player on its side, as the listener left it.
struct NowPlayingSidewaysSettings: Equatable, Codable, Sendable {
    var layout = NowPlayingSidewaysLayout()
    /// The words or Up next have the page: the line was pulled all the way, or the cover swiped away.
    var hidesCover = false

    /// The layout with no room for the small buttons has them in the ••• menu.
    var hidesSmallButtons: Bool { layout.smallButtons == .hidden }

    /// The ready layout the page has, however wide its cover and large its words were made since.
    var readyLayout: NowPlayingReadyLayout { layout.controls == .underCover ? .sidePanel : .balanced }

    /// Takes over a ready layout, with its usual cover. The side the cover is on stays, since it goes with the hand
    /// that holds the phone, and so does the words' size, which goes with the listener's eyes.
    mutating func use(_ ready: NowPlayingReadyLayout, on page: NowPlayingStageGeometry) {
        hidesCover = false
        let old = layout
        layout = ready.layout(isTablet: page.isTablet)
        layout.coverIsLeading = old.coverIsLeading
        layout.lyricsSize = old.lyricsSize
    }

    static let lyricsSizes: ClosedRange<CGFloat> = 0.6...1.6

    mutating func resizeLyrics(by step: CGFloat) { resizeLyrics(to: layout.lyricsSize + step) }

    mutating func resizeLyrics(to size: CGFloat) {
        let size = min(Self.lyricsSizes.upperBound, max(Self.lyricsSizes.lowerBound, size))
        layout.lyricsSize = (size * 100).rounded() / 100
    }

    static let key = "nowPlaying.sideways"

    static func saved(isPad: Bool) -> Self { read(UserDefaults.standard.data(forKey: key), isPad: isPad) }

    static func read(_ data: Data?, isPad: Bool) -> Self {
        var settings =
            data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
            ?? Self(layout: NowPlayingReadyLayout.balanced.layout(isTablet: isPad))
        settings.layout.leaveRetiredLayouts(isTablet: isPad)
        // On an iPad the cover is back when the player opens and when the iPad is turned: without it the page on its
        // side looks like the upright one, and nothing on it says where the cover went.
        if isPad { settings.hidesCover = false }
        return settings
    }

    func save() {
        #if DEBUG
        // The measuring tour drags the line and the cover about: the listener's own arrangement stays as it was.
        // The same goes for a touch test on somebody's own iPad.
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-SongbirdDebugPlayerAudit"), !arguments.contains("-SongbirdDebugKeepLayout") else {
            return
        }
        #endif
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

extension NowPlayingSidewaysSettings {
    /// As forgiving as the layout's.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        layout = (try? values.decode(NowPlayingSidewaysLayout.self, forKey: .layout)) ?? layout
        hidesCover = (try? values.decode(Bool.self, forKey: .hidesCover)) ?? hidesCover
    }
}

extension NowPlayingSidewaysLayout {
    /// Two more layouts could be chosen once: one had a phone's buttons under the words, the other the largest cover
    /// and no small buttons. A page still in one of them takes the places of the balanced layout, since the arrange
    /// page no longer knows its own. What came with the old layout goes; a width or a size of the listener's own stays.
    fileprivate mutating func leaveRetiredLayouts(isTablet: Bool) {
        let usual = NowPlayingReadyLayout.balanced.layout(isTablet: isTablet)
        // On an iPad the buttons under the words are the usual ones, in the bar along the lower edge.
        guard controls != .underCover, smallButtons == .hidden || (!isTablet && controls == .belowLyrics) else {
            return
        }
        controls = usual.controls
        smallButtons = usual.smallButtons
        if coverShare == 1 { coverShare = usual.coverShare }
        if !isTablet, lyricsSize == 0.9 { lyricsSize = usual.lyricsSize }
    }
}

/// The small buttons of the player, in their order.
enum NowPlayingSmallButton: CaseIterable, Sendable {
    case playOn, karaoke, translate, sleepTimer
}

/// Where the small buttons stand in their row.
enum NowPlayingSmallButtonColumns {
    static let button: CGFloat = 44

    /// The middles of the upright bar's small buttons, spread evenly from edge to edge. With the service's mark they
    /// are five, each under one of the five large ones; where a server has no mark, or the phone no karaoke, the ones
    /// that are left share the row.
    static func centers(count: Int, width: CGFloat) -> [CGFloat] {
        guard count > 1 else { return count == 1 ? [width / 2] : [] }
        let step = max(button, (width - button) / CGFloat(count - 1))
        return (0..<count).map { width / 2 + (CGFloat($0) - CGFloat(count - 1) / 2) * step }
    }

    /// Under an iPad's wide controls: each small button stands under a large one, the outer two at the edges. A row
    /// too narrow for that, as beside the name, holds them side by side.
    static func tabletCenters(count: Int, width: CGFloat) -> [CGFloat] {
        guard count > 0 else { return [] }
        guard width >= 5 * button else { return (0..<count).map { (CGFloat($0) + 0.5) * width / CGFloat(count) } }
        let columns: [Int]
        switch count {
        case 1: columns = [2]
        case 2: columns = [1, 3]
        case 3: columns = [0, 2, 4]
        case 4: columns = [0, 1, 3, 4]
        default: return centers(count: count, width: width)
        }
        return columns.map { button / 2 + CGFloat($0) * (width - button) / 4 }
    }
}

/// One of the name's two homes. It fades from one to the other: moving there, it would cross the cover.
struct NowPlayingStageNamePlace: Equatable, Sendable {
    /// The width includes the buttons at the row's end.
    var frame: CGRect
    var scale: CGFloat = 1
    var opacity: CGFloat

    /// It shows only in the part of the way nearest its own home, `near`, whichever way the pieces are going.
    /// `moved` is how far its frame is by then.
    func mixed(with other: Self, by t: CGFloat, moved: CGFloat, near: CGFloat) -> Self {
        let isLeaving = opacity > other.opacity
        let faded = isLeaving ? min(1, t / near) : max(0, (t - 1 + near) / near)
        return Self(
            frame: frame.mixed(with: other.frame, by: moved), scale: scale + (other.scale - scale) * moved,
            opacity: opacity + (other.opacity - opacity) * faded)
    }
}

/// Where the controls are in the bar along the lower edge of an iPad on its side, in the bar's own frame. The bar is as
/// wide as the page: the name, the small cover and the small buttons lie in it as pieces of their own.
struct NowPlayingStageBarPlan: Equatable, Sendable {
    /// The playing position with its times at the two ends, which are level with the middle of its first `lineHeight`.
    var line: CGRect
    static let lineHeight: CGFloat = 20
    /// Everything over this belongs to the playing position.
    var rowTop: CGFloat
    /// The middle of Play, and how far Previous and Next are from it.
    var play: CGPoint
    var spacing: CGFloat
    /// The song's source and quality, under Play.
    var label: CGRect
    /// The middles of the last two buttons. A server without lyrics has no use for the first.
    var lyrics: CGPoint?
    var queue: CGPoint

    /// The three large buttons with what is under them.
    var middle: CGRect {
        CGRect(x: label.minX, y: play.y - 28, width: label.width, height: label.maxY - play.y + 28)
    }

    /// Where the bar has something to touch. The rest of it is for the pieces that lie in it.
    func contains(_ point: CGPoint) -> Bool {
        point.y < rowTop || middle.contains(point)
            || [lyrics, queue].compactMap(\.self).contains { max(abs(point.x - $0.x), abs(point.y - $0.y)) <= 26 }
    }
}

/// Where a row of buttons sits. Between two places it fades out of one and into the other, each time at rest: moving,
/// it would cross the cover or the lyrics, and changing its width would lay it out again for every frame.
struct NowPlayingStageRowPlace: Equatable, Sendable {
    var frame: CGRect
    var opacity: CGFloat
    /// Everything on one line, where there is width for it: more height for the lyrics.
    var isOneLine = false
    /// Sideways, which of the page's places this is.
    var spot: NowPlayingSidewaysLayout.Place?
    /// The controls lie in an iPad's bar, at these places.
    var plan: NowPlayingStageBarPlan?

    /// The buttons in one place are the ones in the other: only how they show can differ. A cover's width that went
    /// through its share of the page comes back a hair off.
    func matches(_ other: Self) -> Bool {
        isOneLine == other.isOneLine && plan == other.plan && abs(frame.minX - other.frame.minX) < 0.05
            && abs(frame.minY - other.frame.minY) < 0.05 && abs(frame.width - other.frame.width) < 0.05
            && abs(frame.height - other.frame.height) < 0.05
    }

    /// Only the width and the position differ, as while the cover beside the lyrics changes its size.
    func isSamePlace(as other: Self) -> Bool {
        spot == other.spot && isOneLine == other.isOneLine && (plan == nil) == (other.plan == nil)
    }

    /// Whether this row has something to touch there.
    func contains(_ point: CGPoint) -> Bool {
        guard frame.contains(point) else { return false }
        return plan?.contains(CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)) ?? true
    }

    /// A row the lyrics are coming to leaves ahead of them, and one they are leaving waits until they have.
    /// `leavesFirst`: the cover comes that way before the lyrics do.
    func mixed(
        with other: Self, by t: CGFloat, from pane: CGRect, to otherPane: CGRect, leavesFirst: Bool = false
    ) -> Self {
        guard !matches(other) else {
            var mixed = self
            mixed.opacity += (other.opacity - opacity) * t
            return mixed
        }
        let isGone = opacity == 0 ? 0 : leavesFirst ? 0.15 : Self.leavingEnds(frame, from: pane, to: otherPane)
        let begins = max(isGone, Self.enteringBegins(other.frame, from: pane, to: otherPane))
        if t < begins {
            var leaving = self
            leaving.opacity *= isGone > 0 ? max(0, 1 - t / isGone) : 0
            return leaving
        }
        var entering = other
        entering.opacity *= (t - begins) / (1 - begins)
        return entering
    }

    /// How far along the lyrics are when they get to this row.
    private static func leavingEnds(_ row: CGRect, from pane: CGRect, to other: CGRect) -> CGFloat {
        stride(from: 0.4, to: 0.15, by: -0.05).first { !pane.mixed(with: other, by: $0).intersects(row) } ?? 0.15
    }

    /// How far along they are once they have left it.
    static func enteringBegins(_ row: CGRect, from pane: CGRect, to other: CGRect) -> CGFloat {
        stride(from: 0.5, to: 0.85, by: 0.05).first { !pane.mixed(with: other, by: $0).intersects(row) } ?? 0.85
    }
}

extension CGRect {
    /// The frame on its way to another.
    fileprivate func mixed(with other: CGRect, by t: CGFloat) -> CGRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return CGRect(
            x: mix(minX, other.minX), y: mix(minY, other.minY), width: mix(width, other.width),
            height: mix(height, other.height))
    }
}

enum NowPlayingStageCoverChange: Sendable {
    case shrinks, grows, stays
}

/// Where every piece of the player is: at rest at one size, or on its way between two.
struct NowPlayingStagePlacement: Equatable, Sendable {
    var cover: CGRect
    var coverRadius: CGFloat
    /// The row the name shares with the buttons at its end.
    var name: CGRect
    /// The name under the cover, and the one beside it. At rest one of them shows, in `name`'s place.
    var nameBelow: NowPlayingStageNamePlace
    var nameBeside: NowPlayingStageNamePlace
    /// The part of the lyrics or Up next that shows.
    var pane: CGRect
    /// The lyrics are laid out once, at their full size, and drawn at this scale, so their line breaks never move.
    var lyricsScale: CGFloat
    /// The playing position with its times, and the five buttons.
    var controls: NowPlayingStageRowPlace
    /// AirPlay, karaoke, translate and the sleep timer.
    var smallButtons: NowPlayingStageRowPlace
    /// How far the picture's lower part dissolves for controls that sit on it.
    var coverShade: CGFloat = 0
    /// Sideways, the middle of the line that makes the cover larger and smaller.
    var divider: CGFloat? = nil
    /// Upright, the glass both rows of buttons lie on. Sideways they lie on the page itself.
    var bar: CGRect? = nil
    /// How far the bar and its rows are pushed down from their places, on their way off the page.
    var barDrop: CGFloat = 0
    /// The star and the menu at the end of the name's row.
    var actionsOpacity: CGFloat = 1

    /// An iPad's bar has the controls, here or on the page this one is on its way to.
    func hasBarPlan(orOn other: Self?) -> Bool { controls.plan != nil || other?.controls.plan != nil }

    /// Where a sideways swipe changes songs: in an iPad's bar the name's whole room, also where a short name leaves it.
    var nameArea: CGRect { controls.plan == nil ? name : name.union(nameBeside.frame) }

    /// The name is in another part of the page, rather than a little aside: on its way there it would cross the buttons.
    func isElsewhere(than other: Self) -> Bool {
        max(abs(name.minX - other.name.minX), abs(name.minY - other.name.minY)) > 90
    }

    /// The cover still has to cross the name's row, or the name isn't back from that yet.
    func coversName(onTheWayTo other: Self) -> Bool {
        (0...10).contains { mixed(with: other, by: CGFloat($0) / 10).actionsOpacity < 0.5 }
    }

    /// How much of the name and its buttons shows beside this cover. In an iPad's bar they and the small cover share
    /// one row, and the cover comes in over them: none of them shows until it has passed.
    private var nameClearance: CGFloat {
        let row = nameArea.union(name)
        let gap = max(
            row.minX - cover.maxX, cover.minX - row.maxX, row.minY - cover.maxY, cover.minY - row.maxY)
        return min(1, max(0, gap / 8))
    }

    /// Which way the cover goes between its big and its small place, if it does.
    func coverChange(to other: Self) -> NowPlayingStageCoverChange {
        cover.width > other.cover.width * 2 ? .shrinks : other.cover.width > cover.width * 2 ? .grows : .stays
    }

    func mixed(with other: Self, by amount: CGFloat) -> Self {
        guard amount > 0 else { return self }
        guard amount < 1 else { return other }
        let t = amount
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        // The cover shrinks ahead of the lyrics that take its place, and grows only once they have made room.
        let c =
            switch coverChange(to: other) {
            case .shrinks: 1 - (1 - t) * (1 - t)
            case .grows: t * t
            case .stays: t
            }
        let isInBar = hasBarPlan(orOn: other)
        var mixed = Self(
            cover: cover.mixed(with: other.cover, by: c),
            coverRadius: coverRadius + (other.coverRadius - coverRadius) * c,
            name: name.mixed(with: other.name, by: isInBar ? c : t),
            // Farther from home, the shrinking cover's lower edge and the lyrics close in on the name between them.
            nameBelow: nameBelow.mixed(with: other.nameBelow, by: t, moved: t, near: 0.25),
            // This one follows the cover's trailing edge.
            nameBeside: nameBeside.mixed(with: other.nameBeside, by: t, moved: c, near: 0.7),
            pane: pane.mixed(with: other.pane, by: t),
            lyricsScale: mix(lyricsScale, other.lyricsScale),
            controls: controls.mixed(
                with: other.controls, by: t, from: pane, to: other.pane, leavesFirst: isInBar),
            smallButtons: smallButtons.mixed(
                with: other.smallButtons, by: t, from: pane, to: other.pane, leavesFirst: isInBar),
            coverShade: mix(coverShade, other.coverShade),
            divider: divider.flatMap { from in other.divider.map { from + ($0 - from) * t } },
            bar: other.bar, barDrop: mix(barDrop, other.barDrop)
        )
        if isInBar {
            // Pieces caught on their way can be fainter than where they are says; that is made up for within a bit.
            let late = (nameBeside.opacity - nameClearance) * max(0, 1 - 5 * t)
            mixed.nameBeside.opacity = min(1, max(0, mixed.nameClearance + late))
            mixed.actionsOpacity = mixed.nameBeside.opacity
        }
        return mixed
    }
}

/// The phone player's layout at each size, upright and sideways. The stage runs from the top of the safe area to the
/// bottom of the screen, inside the side safe areas.
struct NowPlayingStageGeometry: Equatable, Sendable {
    let size: CGSize
    /// The Home indicator's room at the bottom, which the lyrics may run through but buttons keep clear of.
    let bottomInset: CGFloat
    let isSideways: Bool
    /// The name and artist's height at their large size.
    let nameHeight: CGFloat
    /// The playing position, its times and the five buttons, one row over the other.
    var controlsHeight: CGFloat = 104
    /// How many of the small buttons there are; without any, their row takes no room.
    var smallButtonCount = 4
    /// Used while the phone lies sideways.
    var sidewaysLayout = NowPlayingSidewaysLayout()
    /// A wide window on an iPad, whichever way it is held. `isSideways` is set with it: nothing hides there, the line
    /// and the ready layouts work, and the buttons lie on the page.
    var isTablet = false
    /// How wide the name and artist would like to be at their large size: in an iPad's bar the star follows them.
    var nameWidth: CGFloat? = nil
    /// Servers without lyrics have no button for them.
    var hasLyricsButton = true
    /// The sleep timer's button also says how long it still runs, where there is room.
    var sleepTimerRuns = false

    /// Taller than wide, an iPad has the lyrics under the cover rather than beside it.
    var isStacked: Bool { isTablet && size.height > size.width }
    /// On its side an iPad has a bar along the lower edge, which stands still while the cover comes and goes. Only in
    /// the layout with everything under the cover, the page beside that cover has none.
    private var hasBarBesideCover: Bool { isTablet && !isStacked && sidewaysLayout.controls != .underCover }

    /// The words' size in the lyrics' own layout, against the usual one.
    static let lyricsTextScale: CGFloat = 1.09
    /// The side the cover is drawn at; every other size is this one scaled. An iPad's is drawn larger, to stay sharp.
    var coverSide: CGFloat { isTablet ? 600 : 360 }
    /// The lyrics' own left edge inside their pane.
    static let lyricsLeading: CGFloat = 24
    static let lyricsTrailing: CGFloat = 22
    /// Up next's rows' own margin at either side.
    static let queueMargin: CGFloat = 20
    private static let widestQueue: CGFloat = 760
    /// The width taken by the star and the menu.
    static let actionsWidth: CGFloat = 92
    static let smallButtonsHeight: CGFloat = 44
    static let oneLineHeight: CGFloat = 54
    /// Six buttons' worth beside a position bar still long enough to aim at.
    static let oneLineWidth: CGFloat = 480

    private static let margin: CGFloat = 24
    private static let barMargin: CGFloat = 14
    /// From the bar's edges to the rows on it; over them there is room for its handle.
    private static let barInset: CGFloat = 16
    private static let barTop: CGFloat = 20
    private static let barBottom: CGFloat = 6
    private var sidewaysMargin: CGFloat { !isTablet ? 12 : isStacked || size.width < 900 ? 32 : 36 }
    /// Between the cover's column and the lyrics', with the line in the middle.
    private static let sidewaysGap: CGFloat = 40
    private var barPageGap: CGFloat { size.width < 900 ? 40 : 56 }
    private static let uprightLyricsScale: CGFloat = 0.8
    /// Sideways, words set in longer lines than this are hard to follow across the screen. In the lyrics' own layout,
    /// which keeps one text size both ways round, so turning the phone only changes where the lines break.
    /// An iPad's has room for most lines in two rows, both beside the cover and, much larger, on the whole page. The
    /// longer side of the screen decides, so that turning it breaks no line anew.
    private var widestSidewaysColumn: CGFloat {
        guard isTablet else { return 484 }
        return isLargeTablet ? 530 : max(size.width, size.height) >= 1120 ? 500 : 470
    }
    private static let sidewaysLyricsScale: CGFloat = 1.36
    /// An iPad is read from farther away. With the page to themselves the words grow once more, but not so far that
    /// only three or four lines have room.
    private var tabletLyricsScale: CGFloat { isLargeTablet ? 1.48 : 1.36 }
    private var tabletPageLyricsScale: CGFloat { isLargeTablet ? 1.75 : 1.6 }
    /// The 13-inch screen, whichever way it is held.
    private var isLargeTablet: Bool { isTablet && min(size.width, size.height) >= 900 }
    /// Controls spread wider than this fall apart: the lyrics' column gets wider than them when the cover is small.
    private static let widestTabletControls: CGFloat = 560
    /// The narrowest cover the controls fit on.
    private static let smallestCoverForControls: CGFloat = 230
    private static let smallNameScale: CGFloat = 0.8
    private static let bigRadius: CGFloat = 16
    private static let smallRadius: CGFloat = 9

    /// Room for the buttons, clear of the Home indicator.
    private var usableHeight: CGFloat { max(1, size.height - bottomInset) }

    /// The height of the lyrics' lower edge, over which they or the rows fade out.
    static func paneFade(_ height: CGFloat) -> CGFloat { min(56, height * 0.2) }

    /// The lyrics' size in their own layout, which stays the same at every size of the pane. The smaller words of the
    /// half pane can show more lines than the full one has room for, so the taller of the two counts. Both are counted
    /// with the bar away: its leaving then only uncovers lines that are there already.
    var lyricsLayout: CGSize {
        let full = placement(.full, barIsAway: true)
        let half = placement(.half, barIsAway: true)
        return CGSize(
            width: lyricsColumn(full.pane.width) + Self.lyricsLeading + Self.lyricsTrailing,
            height: max(
                full.pane.height / max(0.01, full.lyricsScale), half.pane.height / max(0.01, half.lyricsScale)))
    }

    /// The width the words are set in. Larger words get a narrower column, so they still fit the pane once scaled.
    private func lyricsColumn(_ fullWidth: CGFloat) -> CGFloat {
        guard isSideways else { return fullWidth }
        return (min(widestSidewaysColumn, fullWidth) / max(0.5, sidewaysLayout.lyricsSize)).rounded()
    }

    /// The corner of a cover this wide, on its way between its small and its big place.
    func coverRadius(at side: CGFloat) -> CGFloat {
        let small = placement(.full)
        let big = placement(.half)
        let way = (side - small.cover.width) / max(1, big.cover.width - small.cover.width)
        return small.coverRadius + (big.coverRadius - small.coverRadius) * min(1, max(0, way))
    }

    /// How far the middle of the pane lies from the middle of the lyrics' own layout, in that layout.
    func lyricsCenterShift(_ size: NowPlayingStageSize) -> CGFloat {
        let placement = placement(size)
        let middle = Self.lyricsLeading + placement.pane.width / 2 / max(0.01, placement.lyricsScale)
        return middle - lyricsLayout.width / 2
    }

    /// The part of the lyrics' own layout that a pane of this size hides below its bottom edge. The bar's part counts
    /// with the bar away as well, so the line being sung stays where it is when the bar leaves and comes back.
    func hiddenLyricsHeight(_ size: NowPlayingStageSize) -> CGFloat {
        let placement = placement(size)
        return max(0, lyricsLayout.height - placement.pane.height / max(0.01, placement.lyricsScale))
    }

    /// Up next is a list of ordinary rows, so it is laid out again at each size rather than scaled. The rows bring
    /// their own margins, which hang outside the pane so the rows line up with the name. Upright it only ever shows
    /// with the page to itself, so out of sight it already has that size and a tap on its button finds it ready.
    func queueLayout(_ size: NowPlayingStageSize) -> CGSize {
        queueLayout(in: placement(isSideways ? size : .full).pane)
    }

    /// The same for a pane on its way, under the line beside the cover.
    func queueLayout(in pane: CGRect) -> CGSize {
        CGSize(width: max(1, pane.width - queueInset(pane) * 2) + Self.queueMargin * 2, height: pane.height)
    }

    /// The room left at either side of Up next where an iPad's pane is wider than its rows should be: between a song's
    /// name and the handle at the row's end the eye lost its line.
    func queueInset(_ pane: CGRect) -> CGFloat { isTablet ? max(0, (pane.width - Self.widestQueue) / 2) : 0 }

    /// Whether the small cover, on a page full of lyrics or of Up next, is pulled down into the big one. In an iPad's bar
    /// it lies at the foot of the page, with nowhere to go.
    var pullsSmallCoverDown: Bool { !isSideways && !isTablet }

    /// How far the finger travels between two sizes.
    func travel(isUpright: Bool) -> CGFloat {
        isSideways ? (isUpright ? 170 : 330) : isUpright ? 280 : 260
    }

    /// The same page with a cover this wide.
    func withCover(_ side: CGFloat) -> Self {
        var geometry = self
        let share = min(1, max(smallestSidewaysCover, side) / widestSidewaysCover)
        geometry.sidewaysLayout.coverShare = (share * 1000).rounded() / 1000
        return geometry
    }

    func placement(_ stageSize: NowPlayingStageSize, barIsAway: Bool = false) -> NowPlayingStagePlacement {
        guard isSideways else { return upright(stageSize, barIsAway: barIsAway) }
        guard isTablet else { return sideways(stageSize) }
        if isStacked { return stageSize == .full ? tabletPage : stacked }
        return stageSize == .full ? barLyricsPage : hasBarBesideCover ? barCoverPage : sideways(.half)
    }

    // MARK: Upright

    /// The glass under both rows of buttons. It keeps this place at both sizes, so a second tap finds the same button.
    private var uprightBar: CGRect {
        let smallRow = smallButtonCount > 0 ? Self.smallButtonsHeight + 2 : 0
        let height = Self.barTop + controlsHeight + smallRow + Self.barBottom
        return CGRect(
            x: Self.barMargin, y: size.height - max(bottomInset - Self.barBottom, 8) - height,
            width: max(1, size.width - Self.barMargin * 2), height: height)
    }

    /// How far the bar goes down to be off the page.
    var barTravel: CGFloat { size.height - uprightBar.minY + 12 }

    private func upright(_ stageSize: NowPlayingStageSize, barIsAway: Bool = false) -> NowPlayingStagePlacement {
        let margin = Self.margin
        let width = max(1, size.width - margin * 2)
        let bar = uprightBar
        let row = bar.insetBy(dx: Self.barInset, dy: 0)
        let controls = NowPlayingStageRowPlace(
            frame: CGRect(x: row.minX, y: bar.minY + Self.barTop, width: max(1, row.width), height: controlsHeight),
            opacity: 1)
        let smallButtons = NowPlayingStageRowPlace(
            frame: CGRect(
                x: row.minX, y: bar.maxY - Self.barBottom - Self.smallButtonsHeight, width: max(1, row.width),
                height: Self.smallButtonsHeight),
            opacity: smallButtonCount > 0 ? 1 : 0)
        let barDrop = barIsAway ? barTravel : 0
        // With the bar away the lyrics run down to the Home indicator. The cover keeps its size either way.
        let coverRoom = bar.minY - 8
        let paneBottom = barIsAway ? size.height - max(bottomInset, 10) : coverRoom
        switch stageSize {
        case .full:
            let cover = CGRect(x: margin, y: 20, width: 60, height: 60)
            let name = CGRect(
                x: cover.maxX + 14, y: cover.midY - nameHeight * Self.smallNameScale / 2,
                width: max(1, size.width - margin - cover.maxX - 14), height: nameHeight * Self.smallNameScale)
            let top = max(cover.maxY, name.maxY) + 12
            return NowPlayingStagePlacement(
                cover: cover, coverRadius: Self.smallRadius, name: name,
                // Above the lyrics all the way here from under the big cover.
                nameBelow: NowPlayingStageNamePlace(
                    frame: CGRect(x: margin, y: top - 8 - nameHeight, width: width, height: nameHeight),
                    opacity: 0),
                nameBeside: NowPlayingStageNamePlace(frame: name, scale: Self.smallNameScale, opacity: 1),
                pane: CGRect(x: margin, y: top, width: width, height: max(1, paneBottom - top)), lyricsScale: 1,
                controls: controls, smallButtons: smallButtons, bar: bar, barDrop: barDrop)
        case .half:
            // On a short phone the cover gives way first, so the lyrics keep a few lines.
            let side = min(width, max(120, coverRoom - 16 - 18 - nameHeight - 8 - 150))
            let cover = CGRect(x: (size.width - side) / 2, y: 16, width: side, height: side)
            let name = CGRect(x: margin, y: cover.maxY + 18, width: width, height: nameHeight)
            let top = name.maxY + 8
            return NowPlayingStagePlacement(
                cover: cover, coverRadius: Self.bigRadius, name: name,
                nameBelow: NowPlayingStageNamePlace(frame: name, opacity: 1), nameBeside: hiddenNameBeside(cover),
                pane: CGRect(x: margin, y: top, width: width, height: max(1, paneBottom - top)),
                lyricsScale: Self.uprightLyricsScale, controls: controls, smallButtons: smallButtons, bar: bar,
                barDrop: barDrop)
        }
    }

    /// Upright, the name of the full size waits past the big cover's edge and follows that edge in.
    private func hiddenNameBeside(_ cover: CGRect) -> NowPlayingStageNamePlace {
        var place = upright(.full).nameBeside
        place.frame.origin.x = cover.maxX + 14
        place.opacity = 0
        return place
    }

    // MARK: Sideways

    /// Sideways, one name is always in its own place. The other one is where turning the phone leaves it.
    private func hiddenNameBelow(_ cover: CGRect) -> NowPlayingStageNamePlace {
        NowPlayingStageNamePlace(
            frame: CGRect(
                x: cover.minX, y: cover.maxY + 20, width: max(cover.width, Self.actionsWidth + 200), height: nameHeight
            ), opacity: 0)
    }

    /// The tallest cover the page has room for. On an iPad it also leaves the lyrics and the controls their width.
    var widestSidewaysCover: CGFloat {
        if hasBarBesideCover { return min(barCoverRoom.height, max(1, (size.width - sidewaysMargin * 2) * 0.57)) }
        let tallest = max(1, sidewaysBottom - sidewaysTop)
        return isTablet ? min(tallest, max(1, (size.width - sidewaysMargin * 2) * 0.6)) : tallest
    }
    /// The narrowest: a smaller one goes away. The name or the buttons under it need more width than the cover does.
    var smallestSidewaysCover: CGFloat {
        let layout = sidewaysLayout
        return isTablet || [layout.name, layout.controls, layout.smallButtons].contains(.underCover) ? 220 : 130
    }
    /// The width of the cover's column, whose edge the line follows.
    var sidewaysCover: CGFloat {
        max(smallestSidewaysCover, min(1, sidewaysLayout.coverShare) * widestSidewaysCover)
    }
    private var sidewaysTop: CGFloat { isTablet ? 40 : 24 }
    private var sidewaysBottom: CGFloat { usableHeight - (bottomInset > 0 && !isTablet ? 2 : 12) }

    /// The middle of the line beside the cover.
    var dividerY: CGFloat {
        isTablet && !isStacked ? (sidewaysTop + tabletBar.controls.frame.minY) / 2 : size.height / 2
    }

    /// The page while the line is dragged and the cover is this wide. The lyrics keep their lower edge until it is let
    /// go, when the controls can change places; under its smallest size the cover makes way. `start` is the page the drag began on.
    func divided(cover: CGFloat, from start: NowPlayingStagePlacement) -> NowPlayingStagePlacement {
        var placement = withCover(cover).placement(.half)
        placement.pane.size.height = max(1, start.pane.maxY - placement.pane.minY)
        placement.coverShade = start.coverShade
        guard cover < smallestSidewaysCover else { return placement }
        return placement.mixed(with: self.placement(.full), by: 1 - cover / smallestSidewaysCover)
    }

    private func sideways(_ stageSize: NowPlayingStageSize) -> NowPlayingStagePlacement {
        typealias Place = NowPlayingSidewaysLayout.Place
        let layout = sidewaysLayout
        let left = sidewaysMargin
        let right = size.width - sidewaysMargin
        let top = sidewaysTop
        let bottom = sidewaysBottom
        let coverIsGone = stageSize == .full
        let smallWidth = CGFloat(smallButtonCount) * 46
        var name = layout.name
        var controls = layout.controls
        var small = smallButtonCount > 0 ? layout.smallButtons : .hidden
        let wanted = sidewaysCover
        if coverIsGone {
            // What was with the cover joins the lyrics.
            func moved(_ place: Place, to other: Place) -> Place {
                place == .underCover || place == .onCover ? other : place
            }
            name = moved(name, to: .aboveLyrics)
            controls = moved(controls, to: .belowLyrics)
            small = moved(small, to: .belowLyrics)
        } else if controls == .onCover, wanted < Self.smallestCoverForControls {
            controls = .belowLyrics
        }

        // The cover's column, with what sits under the cover.
        var under: [(piece: Int, height: CGFloat)] = []
        if name == .underCover { under.append((0, nameHeight)) }
        if controls == .underCover { under.append((1, controlsHeight)) }
        if small == .underCover { under.append((2, Self.smallButtonsHeight)) }
        let underHeight = under.reduce(0) { $0 + $1.height + 10 }
        let side = coverIsGone ? 0 : max(80, min(wanted, bottom - top - underHeight))
        let column = coverIsGone ? 0 : wanted
        let columnX = layout.coverIsLeading ? left : right - column
        let textX = coverIsGone || !layout.coverIsLeading ? left : left + column + Self.sidewaysGap
        let textWidth = max(1, coverIsGone ? right - left : right - left - column - Self.sidewaysGap)
        let coverY = top + max(0, (bottom - top - side - underHeight) / 2)

        var frames: [CGRect?] = [nil, nil, nil]
        var y = coverY + side + 10
        for item in under {
            frames[item.piece] = CGRect(x: columnX, y: y, width: column, height: item.height)
            y += item.height + 10
        }

        // The lyrics' column, from the outside in.
        var paneTop = top
        var paneBottom = bottom
        for (piece, place, height) in [
            (0, name, nameHeight), (1, controls, controlsHeight), (2, small, Self.smallButtonsHeight),
        ] where place == .aboveLyrics {
            frames[piece] = CGRect(x: textX, y: paneTop, width: textWidth, height: height)
            paneTop += height + 8
        }
        // Up next begins with its buttons, which stood right under the artist's name.
        if isTablet, paneTop > top { paneTop += 8 }
        var isOneLine = false
        var smallBeside = small == .belowLyrics ? smallWidth + 14 : 0
        if controls == .belowLyrics, !isTablet, textWidth >= Self.oneLineWidth {
            isOneLine = true
            let height = Self.oneLineHeight
            let isBeside = textWidth - smallBeside >= Self.oneLineWidth
            if !isBeside { smallBeside = 0 }
            frames[1] = CGRect(x: textX, y: bottom - height, width: textWidth - smallBeside, height: height)
            if small == .belowLyrics, !isBeside {
                paneBottom = bottom - height
                frames[2] = CGRect(
                    x: textX, y: paneBottom - Self.smallButtonsHeight, width: textWidth, height: Self.smallButtonsHeight
                )
            } else if small == .belowLyrics {
                frames[2] = CGRect(
                    x: textX + textWidth - smallWidth, y: bottom - (height + Self.smallButtonsHeight) / 2,
                    width: smallWidth, height: Self.smallButtonsHeight)
            }
            paneBottom = (isBeside ? bottom - height : paneBottom - Self.smallButtonsHeight) - 8
        } else {
            for (piece, place, height) in [
                (2, small, Self.smallButtonsHeight), (1, controls, controlsHeight),
            ] where place == .belowLyrics {
                paneBottom -= height
                let width = isTablet ? min(textWidth, Self.widestTabletControls) : textWidth
                frames[piece] = CGRect(x: textX, y: paneBottom, width: width, height: height)
                paneBottom -= piece == 1 ? 8 : 4
            }
        }
        if name == .belowLyrics {
            paneBottom -= nameHeight
            frames[0] = CGRect(x: textX, y: paneBottom, width: textWidth, height: nameHeight)
            paneBottom -= 8
        }

        var cover = CGRect(x: columnX + (column - side) / 2, y: coverY, width: side, height: side)
        if coverIsGone {
            if name == .aboveLyrics, var row = frames[0] {
                // The small cover sits beside the name, as it does upright, at the end the big one shrinks to: at the
                // other end it would cross the lyrics on its way.
                cover = CGRect(
                    x: layout.coverIsLeading ? textX : right - 48, y: row.midY - 24, width: 48, height: 48)
                if layout.coverIsLeading { row.origin.x += 62 }
                row.size.width -= 62
                frames[0] = row
            } else {
                cover = CGRect(x: layout.coverIsLeading ? -260 : size.width + 140, y: 130, width: 120, height: 120)
            }
        }
        if controls == .onCover {
            frames[1] = CGRect(
                x: cover.minX + 18, y: cover.maxY - 8 - controlsHeight, width: cover.width - 36,
                height: controlsHeight)
        }

        // Nothing over or under the lyrics: they run on to the screen's edge.
        if paneBottom == bottom { paneBottom = size.height }
        let pane = CGRect(x: textX, y: paneTop, width: textWidth, height: max(1, paneBottom - paneTop))
        let nameRow = frames[0] ?? CGRect(x: right - 50, y: top, width: 50, height: nameHeight)
        func row(_ frame: CGRect?, height: CGFloat, spot: Place, isOneLine: Bool = false) -> NowPlayingStageRowPlace {
            let hidden = CGRect(x: textX, y: size.height + 20, width: textWidth, height: height)
            return NowPlayingStageRowPlace(
                frame: frame ?? hidden, opacity: frame == nil ? 0 : 1, isOneLine: isOneLine, spot: spot)
        }
        let divider =
            coverIsGone
            ? (layout.coverIsLeading ? textX - 11 : right + 11)
            : layout.coverIsLeading ? columnX + column + Self.sidewaysGap / 2 : columnX - Self.sidewaysGap / 2
        // A narrow pane keeps its words a little larger than its width alone would make them.
        let natural = pane.width / lyricsColumn(right - left)
        return NowPlayingStagePlacement(
            cover: cover, coverRadius: coverIsGone ? Self.smallRadius : Self.bigRadius, name: nameRow,
            nameBelow: hiddenNameBelow(cover),
            nameBeside: NowPlayingStageNamePlace(frame: nameRow, opacity: name == .hidden ? 0 : 1),
            pane: pane,
            lyricsScale: min(
                (isTablet ? tabletLyricsScale : Self.sidewaysLyricsScale) * layout.lyricsSize, natural),
            controls: row(frames[1], height: controlsHeight, spot: controls, isOneLine: isOneLine),
            // Under controls that fold onto one line they move up or down with them, all at once.
            smallButtons: row(
                frames[2], height: Self.smallButtonsHeight, spot: small, isOneLine: isOneLine && small == controls),
            coverShade: controls == .onCover ? 1 : 0,
            divider: divider)
    }

    // MARK: iPad on its side

    /// The bar along the lower edge: the playing position across the whole page and one row under it, with the name at
    /// one end, the three large buttons in the middle of the page and the small ones at the other end. In a window too
    /// narrow for that the large buttons get a row of their own.
    private struct TabletBar {
        var controls: NowPlayingStageRowPlace
        var smallButtons: NowPlayingStageRowPlace
        /// The middle of the playing position.
        var line: CGFloat
        /// The row with the name.
        var rowTop: CGFloat
        /// The most the name and its two buttons can take, from the page's edge.
        var nameRoom: CGFloat
    }

    private static let barRowHeight: CGFloat = 64
    /// Play is in the middle of its row, so the quality under it hangs this far below the row.
    private static let barLabelDrop: CGFloat = 14
    /// The small cover's side, as tall as the row, and the room after it.
    private static let barCoverGap: CGFloat = 14
    private static let barMiddleWidth: CGFloat = 236
    /// From one small button to the next.
    private static let barStep: CGFloat = 52
    /// From the page's margin to the middle of the outermost button, so that its symbol ends at the margin.
    private static let barButtonInset: CGFloat = 14
    /// The bar's frame is this much wider than the page's margins at either side, as the outer buttons are.
    private static let barOverhang: CGFloat = 12
    private static let barNameScale: CGFloat = 0.84
    /// A name shorter than this isn't one anybody can read.
    private static let shortestBarName: CGFloat = 120
    /// The words and rows of a page without the big cover: wide enough that neither side looks empty.
    private static let barColumn: CGFloat = 800

    private var tabletBar: TabletBar {
        let margin = sidewaysMargin
        let pageEnd = size.width - margin
        let bottom = size.height - max(26, bottomInset + 8)
        let row = Self.barRowHeight
        let step = Self.barStep
        // Narrow enough that the small buttons stand side by side (`NowPlayingSmallButtonColumns.tabletCenters`).
        let smallWidth =
            smallButtonCount > 0 ? min(219, CGFloat(smallButtonCount) * step + (sleepTimerRuns ? 28 : 0)) : 0
        let modes: CGFloat = hasLyricsButton ? 2 : 1
        let cluster = Self.barButtonInset + step / 2 + (modes - 1) * step + smallWidth
        let side = size.width / 2 - Self.barMiddleWidth / 2 - margin
        let isOneRow =
            side >= max(cluster, row + Self.barCoverGap + Self.shortestBarName + Self.actionsWidth)
        // The label's lower edge is where the bar ends, whether or not a song has one.
        let playTop = bottom + 4 - Self.barLabelDrop - row
        // The large buttons reach a little over their row.
        let rowTop = isOneRow ? playTop : playTop - row - 8
        let line = rowTop - 24
        let frame = CGRect(
            x: margin - Self.barOverhang, y: line - 22, width: size.width - (margin - Self.barOverhang) * 2,
            height: bottom + 4 - line + 22)
        func inBar(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x - frame.minX, y: y - frame.minY) }

        // With the cover at the other side the small buttons change sides as well, but not their order.
        let isLeading = sidewaysLayout.coverIsLeading
        let queue =
            isLeading ? pageEnd - Self.barButtonInset : margin + cluster - step / 2
        let firstMode = queue - (modes - 1) * step
        let middleY = rowTop + row / 2
        // All buttons of a row are on one line, the large ones too.
        let play = inBar(size.width / 2, playTop + row / 2)
        let plan = NowPlayingStageBarPlan(
            line: CGRect(
                x: Self.barOverhang, y: 22 - NowPlayingStageBarPlan.lineHeight / 2, width: pageEnd - margin, height: 44),
            rowTop: rowTop - frame.minY, play: play, spacing: 84,
            label: CGRect(
                x: play.x - Self.barMiddleWidth / 2, y: play.y + row / 2 + Self.barLabelDrop - 22,
                width: Self.barMiddleWidth, height: 22),
            lyrics: hasLyricsButton ? inBar(firstMode, middleY) : nil, queue: inBar(queue, middleY))
        return TabletBar(
            controls: NowPlayingStageRowPlace(frame: frame, opacity: 1, spot: .belowLyrics, plan: plan),
            smallButtons: NowPlayingStageRowPlace(
                frame: CGRect(
                    x: firstMode - step / 2 - smallWidth, y: middleY - Self.smallButtonsHeight / 2,
                    width: smallWidth, height: Self.smallButtonsHeight),
                opacity: smallButtonCount > 0 ? 1 : 0, spot: .belowLyrics),
            line: line, rowTop: rowTop,
            nameRoom: isOneRow ? side - 4 : pageEnd - margin - cluster - 8)
    }

    /// Where a cover beside the lyrics can be: clear of the handle at the top and of the playing position.
    private var barCoverRoom: (top: CGFloat, height: CGFloat) { (60, max(1, tabletBar.line - 48 - 60)) }

    /// The name's row in the bar, which ends with the star and the menu, and the room the name itself has.
    private func barName(_ bar: TabletBar, besideCover: Bool) -> (row: CGRect, text: CGRect) {
        let start = besideCover ? Self.barRowHeight + Self.barCoverGap : 0
        let room = bar.nameRoom - start
        let height = nameHeight * Self.barNameScale
        // The star comes a little after the name's end, however long the name is.
        let wanted = nameWidth.map { ($0 * Self.barNameScale).rounded(.up) + Self.actionsWidth + 10 } ?? room
        let width = min(room, max(Self.actionsWidth + 60, wanted))
        let y = bar.rowTop + (Self.barRowHeight - height) / 2
        guard sidewaysLayout.coverIsLeading else {
            let row = CGRect(x: size.width - sidewaysMargin - start - width, y: y, width: width, height: height)
            return (row, row)
        }
        let row = CGRect(x: sidewaysMargin + start, y: y, width: width, height: height)
        // A swipe brings the next song's name in over all of it.
        return (row, CGRect(x: row.minX, y: y, width: room, height: height))
    }

    /// The big cover beside the lyrics or Up next, over the bar.
    private var barCoverPage: NowPlayingStagePlacement {
        let bar = tabletBar
        let isLeading = sidewaysLayout.coverIsLeading
        let left = sidewaysMargin
        let right = size.width - sidewaysMargin
        let column = sidewaysCover
        let room = barCoverRoom
        let side = max(80, min(column, room.height))
        let columnX = isLeading ? left : right - column
        let textX = isLeading ? left + column + barPageGap : left
        return barPlacement(
            bar, besideCover: false,
            cover: CGRect(
                x: columnX + (column - side) / 2, y: room.top + (room.height - side) / 2, width: side, height: side),
            coverRadius: Self.bigRadius, paneX: textX, paneWidth: right - left - column - barPageGap,
            lyricsScale: tabletLyricsScale,
            divider: isLeading ? textX - barPageGap / 2 : columnX - barPageGap / 2)
    }

    /// The lyrics or Up next with the page over the bar to themselves, in a column in its middle.
    private var barLyricsPage: NowPlayingStagePlacement {
        let bar = tabletBar
        let isLeading = sidewaysLayout.coverIsLeading
        let left = sidewaysMargin
        let right = size.width - sidewaysMargin
        let side = Self.barRowHeight
        let width = min(right - left, max(Self.barColumn, widestSidewaysColumn * tabletPageLyricsScale))
        return barPlacement(
            bar, besideCover: true,
            cover: CGRect(x: isLeading ? left : right - side, y: bar.rowTop, width: side, height: side),
            coverRadius: Self.smallRadius, paneX: (size.width - width) / 2, paneWidth: width,
            lyricsScale: max(tabletPageLyricsScale, width / widestSidewaysColumn),
            divider: isLeading ? left - 16 : right + 16)
    }

    private func barPlacement(
        _ bar: TabletBar, besideCover: Bool, cover: CGRect, coverRadius: CGFloat, paneX: CGFloat, paneWidth: CGFloat,
        lyricsScale: CGFloat, divider: CGFloat
    ) -> NowPlayingStagePlacement {
        let name = barName(bar, besideCover: besideCover)
        let top = sidewaysTop
        let pane = CGRect(
            x: paneX, y: top, width: max(1, paneWidth), height: max(1, bar.controls.frame.minY - top))
        let natural = pane.width / lyricsColumn(size.width - sidewaysMargin * 2)
        return NowPlayingStagePlacement(
            cover: cover, coverRadius: coverRadius, name: name.row, nameBelow: hiddenNameBelow(cover),
            nameBeside: NowPlayingStageNamePlace(frame: name.text, scale: Self.barNameScale, opacity: 1), pane: pane,
            lyricsScale: min(lyricsScale * sidewaysLayout.lyricsSize, natural), controls: bar.controls,
            smallButtons: bar.smallButtons, divider: divider)
    }

    // MARK: iPad held upright

    /// An iPad held upright: the cover with the name and the controls at its side, and the lyrics across the page.
    private var stacked: NowPlayingStagePlacement {
        let page = CGRect(
            x: sidewaysMargin, y: sidewaysTop, width: max(1, size.width - sidewaysMargin * 2),
            height: max(1, sidewaysBottom - sidewaysTop))
        let side = min(page.width * 0.46, page.height * 0.36).rounded()
        let cover = CGRect(x: page.minX, y: page.minY, width: side, height: side)
        let columnX = cover.maxX + 32
        let column = max(1, page.maxX - columnX)
        let smallHeight = smallButtonCount > 0 ? Self.smallButtonsHeight + 6 : 0
        // In the middle of the cover's height.
        var y = cover.midY - (nameHeight + 20 + controlsHeight + smallHeight) / 2
        let name = CGRect(x: columnX, y: y, width: column, height: nameHeight)
        y = name.maxY + 20
        let controls = CGRect(x: columnX, y: y, width: column, height: controlsHeight)
        let small = CGRect(x: columnX, y: controls.maxY + 6, width: column, height: Self.smallButtonsHeight)
        return tabletPlacement(
            page: page, cover: cover, coverRadius: Self.bigRadius, name: name, controls: controls, small: small,
            paneTop: cover.maxY + 24, lyricsScale: tabletLyricsScale)
    }

    /// The lyrics or Up next with an upright iPad's page to themselves, under one strip with everything else: the name level
    /// with the playing position, the small buttons with the large ones. The name is as large as in the bar of an iPad on
    /// its side: at its full size a title of four short words lost its last letters here.
    private var tabletPage: NowPlayingStagePlacement {
        let page = CGRect(
            x: sidewaysMargin, y: sidewaysTop, width: max(1, size.width - sidewaysMargin * 2),
            height: max(1, sidewaysBottom - sidewaysTop))
        let smallHeight = smallButtonCount > 0 ? Self.smallButtonsHeight : 0
        let height = max(controlsHeight, nameHeight + smallHeight)
        // Its lower edge is the large buttons' own, inside their touch area. In a narrow window it makes room for the
        // name.
        let side = min(height - 8, (page.width * 0.13).rounded())
        let cover = CGRect(x: page.minX, y: page.minY + (height - 8 - side) / 2, width: side, height: side)
        let controlsWidth = min(460, max(300, page.width * 0.4))
        let controls = CGRect(
            x: page.maxX - controlsWidth, y: page.minY, width: controlsWidth, height: controlsHeight)
        let columnX = cover.maxX + 16
        let column = max(1, controls.minX - 28 - columnX)
        // The large buttons' row is the last 56 points of the controls.
        let smallY = max(page.minY + nameHeight, controls.maxY - 28 - Self.smallButtonsHeight / 2)
        // The letters begin a little under the name's own top edge.
        let stripNameHeight = nameHeight * Self.barNameScale
        let nameY = smallHeight > 0 ? page.minY - 4 : page.minY + (height - 8 - stripNameHeight) / 2
        let name = CGRect(x: columnX, y: nameY, width: column, height: stripNameHeight)
        let small = CGRect(
            x: columnX, y: smallY, width: min(column, CGFloat(max(1, smallButtonCount)) * 46),
            height: Self.smallButtonsHeight)
        var placement = tabletPlacement(
            page: page, cover: cover, coverRadius: Self.smallRadius, name: name, nameScale: Self.barNameScale,
            controls: controls, small: small, paneTop: page.minY + height + 20, lyricsScale: tabletPageLyricsScale)
        // The first symbol, not its touch area, lines up with the name's first letter, whichever side the cover is on.
        placement.smallButtons.frame.origin.x = placement.name.minX - 13
        return placement
    }

    private func tabletPlacement(
        page: CGRect, cover: CGRect, coverRadius: CGFloat, name: CGRect, nameScale: CGFloat = 1, controls: CGRect,
        small: CGRect, paneTop: CGFloat, lyricsScale: CGFloat
    ) -> NowPlayingStagePlacement {
        let isLeading = sidewaysLayout.coverIsLeading
        // The other way round, everything beside the cover changes sides with it.
        func sided(_ frame: CGRect) -> CGRect {
            isLeading ? frame : frame.offsetBy(dx: page.minX + page.maxX - frame.minX - frame.maxX, dy: 0)
        }
        // Nothing is under the lyrics: they run on to the screen's edge.
        let pane = CGRect(x: page.minX, y: paneTop, width: page.width, height: max(1, size.height - paneTop))
        let cover = sided(cover)
        let name = sided(name)
        let natural = pane.width / lyricsColumn(page.width)
        return NowPlayingStagePlacement(
            cover: cover, coverRadius: coverRadius, name: name, nameBelow: hiddenNameBelow(cover),
            nameBeside: NowPlayingStageNamePlace(frame: name, scale: nameScale, opacity: 1), pane: pane,
            lyricsScale: min(lyricsScale * sidewaysLayout.lyricsSize, natural),
            controls: NowPlayingStageRowPlace(frame: sided(controls), opacity: 1, spot: .aboveLyrics),
            smallButtons: NowPlayingStageRowPlace(
                frame: sided(small), opacity: smallButtonCount > 0 ? 1 : 0, spot: .aboveLyrics))
    }
}

// MARK: Arranging

extension NowPlayingStageGeometry {
    static let arrangingSpring: TimeInterval = 0.4
    private static let arrangedPageTop: CGFloat = 8

    /// The height of the choices under the page. An iPad has room for larger pictures on them.
    private var arrangeRowHeight: CGFloat { isTablet ? 56 : 48 }
    private var arrangeRowGap: CGFloat { isTablet ? 14 : 10 }

    /// Where the page is while it is arranged: only as much smaller as the row of choices under it needs.
    var arrangedPage: CGRect {
        let height = max(1, arrangeRow.minY - arrangeRowGap - Self.arrangedPageTop)
        let width = size.width * height / max(1, size.height)
        return CGRect(x: (size.width - width) / 2, y: Self.arrangedPageTop, width: width, height: height)
    }

    /// The room for the row of choices. It can be wider than the smaller page over it.
    var arrangeRow: CGRect {
        let margin: CGFloat = isTablet ? 20 : 12
        // A phone with a Home button has no inset there, but its row doesn't touch the edge either.
        let bottom = size.height - max(bottomInset, 12)
        return CGRect(
            x: margin, y: bottom - arrangeRowHeight, width: max(1, size.width - margin * 2), height: arrangeRowHeight)
    }

    /// The layouts to choose from. An iPad held upright has a single one.
    var readyLayouts: [NowPlayingReadyLayout] { isStacked ? [] : NowPlayingReadyLayout.allCases }
}

/// What a drag on the player asks for when the finger lifts.
enum NowPlayingStageDrag {
    /// How fast the pieces already head for their rest, as a share of the way still to go in a second. A finger that
    /// was going the other way counts against it.
    static func approach(
        after translation: CGFloat, velocity: CGFloat, travel: CGFloat, changesSize: Bool
    ) -> CGFloat {
        let direction: CGFloat = translation < 0 ? -1 : 1
        let left = changesSize ? travel - abs(translation) : abs(translation)
        let speed = (changesSize ? direction : -direction) * velocity
        // Much faster than this and a spring without a bounce shoots past its end.
        return min(12, max(-12, speed / max(24, left)))
    }

    /// The angle the cover comes to rest at: showing `isTurned`'s side, the nearest one, or the next one the way it
    /// was dragged.
    static func restAngle(isTurned: Bool, from angle: Double, heading: Double?) -> Double {
        let side = isTurned ? 180.0 : 0
        let turns = (angle - side) / 360
        guard let heading else { return side + 360 * turns.rounded() }
        return side + 360 * (heading > 0 ? (turns + 0.01).rounded(.up) : (turns - 0.01).rounded(.down))
    }

    private static let pullDistance: CGFloat = 80
    private static let turnDistance: CGFloat = 90
    private static let barDistance: CGFloat = 44
    private static let flickDistance: CGFloat = 24
    private static let flickSpeed: CGFloat = 500

    /// Far enough, or a quick flick the same way.
    private static func commits(_ distance: CGFloat, velocity: CGFloat, needed: CGFloat) -> Bool {
        abs(distance) > needed
            || (abs(distance) > flickDistance && velocity * distance > 0 && abs(velocity) > flickSpeed)
    }

    /// The size a pull heads for: up or to the left makes the lyrics larger, down or to the right smaller.
    static func heading(from size: NowPlayingStageSize, translation: CGFloat) -> NowPlayingStageSize {
        translation < 0 ? size.larger : translation > 0 ? size.smaller : size
    }

    static func size(
        after translation: CGFloat, velocity: CGFloat, from size: NowPlayingStageSize
    ) -> NowPlayingStageSize {
        commits(translation, velocity: velocity, needed: pullDistance)
            ? heading(from: size, translation: translation) : size
    }

    static func turnsCover(after translation: CGFloat, velocity: CGFloat) -> Bool {
        commits(translation, velocity: velocity, needed: turnDistance)
    }

    /// The cover's angle under the finger: most of a half turn for a pull across the phone.
    static func turn(_ translation: CGFloat) -> Double { Double(min(180, max(-180, translation * 0.72))) }

    /// A drag that begins sideways, and not at the screen's leading edge heading in, which closes the player.
    static func begins(velocity: CGPoint, startX: CGFloat, edgeWidth: CGFloat = 22) -> Bool {
        guard abs(velocity.x) > abs(velocity.y) else { return false }
        return startX > edgeWidth || velocity.x < 0
    }

    /// A finger going down on the bar takes hold of it. On the playing position it has to go almost straight down:
    /// anything else there scrubs.
    static func takesBar(velocity: CGPoint, isOnPosition: Bool) -> Bool {
        velocity.y > abs(velocity.x) * (isOnPosition ? 2 : 1)
    }

    /// Whether the bar goes once it is let go this far below its place.
    static func putsBarAway(after drop: CGFloat, velocity: CGFloat) -> Bool {
        drop > barDistance ? velocity > -flickSpeed : drop > barDistance / 3 && velocity > flickSpeed
    }

    /// A drag that begins upright and changes the size: up, for the lyrics to take the page, and down from the small
    /// cover, for the big one to come back. Every other way down is left to the swipe that closes the player.
    static func beginsUpright(velocity: CGPoint, size: NowPlayingStageSize, isOnSmallCover: Bool = false) -> Bool {
        guard abs(velocity.y) > abs(velocity.x) else { return false }
        return velocity.y < 0 ? size == .half : size == .full && isOnSmallCover
    }

    /// Whether a drag on the small cover takes it down, which is anything not clearly sideways: a thumb that comes down
    /// from the page's corner swings to a side. Read as a swipe to another song, such a pull left the cover where it was
    /// and could start the song over.
    static func pullsSmallCover(_ way: CGPoint) -> Bool { way.y > 0 && way.y > abs(way.x) * 0.5 }

    /// The name and the cover take a drag only when it is clearly sideways. One on a slant downward is somebody closing
    /// the player: taken for a swipe, it left the page standing.
    static func swipes(_ way: CGPoint) -> Bool { abs(way.x) > max(abs(way.y), way.y * 1.6) }

    /// A finger's first points say little. A drag that began as the other kind changes over once its way is plain: to
    /// the pull when it has gone further down than across,
    static func swipeBecomesPull(_ way: CGPoint) -> Bool { way.y > 20 && way.y > abs(way.x) }
    /// and to the swipe when it has gone well across and hardly down.
    static func pullBecomesSwipe(_ way: CGPoint) -> Bool { abs(way.x) > 24 && abs(way.x) > abs(way.y) * 2.5 }

    /// iOS takes the player down itself for a finger that goes almost straight down, and refuses one at a slant.
    static func pullsPlayerAtSlant(_ way: CGPoint) -> Bool { way.y > 0 && abs(way.x) > way.y * 0.36 && !swipes(way) }

    /// Whether a slanted pull closes the player as it is let go.
    static func closesPlayer(after drop: CGFloat, velocity: CGFloat) -> Bool {
        drop > 60 && velocity > -flickSpeed || drop + velocity / 4 > 160
    }
}
