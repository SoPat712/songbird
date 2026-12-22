import CoreGraphics
import Foundation

/// How much of the phone's player the lyrics or Up next take.
enum NowPlayingStageSize: Int, CaseIterable, Comparable, Sendable {
    /// Only the cover, with its controls, and the song's name.
    case cover
    /// The lyrics or Up next beside the big cover.
    case half
    /// The lyrics or Up next fill the screen, with a small cover beside the name.
    case full

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var larger: Self { Self(rawValue: rawValue + 1) ?? self }
    var smaller: Self { Self(rawValue: rawValue - 1) ?? self }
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

extension CGRect {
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
    /// The opacity of the controls that sit on the cover.
    var coverControls: CGFloat
    /// The row the name shares with the buttons at its end.
    var name: CGRect
    /// The name under the cover, and the one beside it. At rest one of them shows, in `name`'s place.
    var nameBelow: NowPlayingStageNamePlace
    var nameBeside: NowPlayingStageNamePlace
    /// The part of the lyrics or Up next that shows.
    var pane: CGRect
    /// The lyrics are laid out once, at their full size, and drawn at this scale, so their line breaks never move.
    var lyricsScale: CGFloat
    var paneOpacity: CGFloat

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
        // Buttons on a cover that is shrinking away are gone before it is too small to press them.
        let controls =
            coverControls > other.coverControls
            ? max(0, coverControls * (1 - t * 2.5)) : mix(coverControls, other.coverControls)
        return Self(
            cover: cover.mixed(with: other.cover, by: c),
            coverRadius: coverRadius + (other.coverRadius - coverRadius) * c,
            coverControls: controls, name: name.mixed(with: other.name, by: t),
            // Farther from home, the shrinking cover's lower edge and the lyrics close in on the name between them.
            nameBelow: nameBelow.mixed(with: other.nameBelow, by: t, moved: t, near: 0.25),
            // This one follows the cover's trailing edge.
            nameBeside: nameBeside.mixed(with: other.nameBeside, by: t, moved: c, near: 0.7),
            pane: pane.mixed(with: other.pane, by: t),
            lyricsScale: mix(lyricsScale, other.lyricsScale), paneOpacity: mix(paneOpacity, other.paneOpacity)
        )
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

    /// The side the cover is drawn at; every other size is this one scaled.
    static let coverSide: CGFloat = 360
    /// The lyrics' own left edge inside their pane.
    static let lyricsLeading: CGFloat = 24
    static let lyricsTrailing: CGFloat = 22
    /// Up next's rows' own margin at either side.
    static let queueMargin: CGFloat = 20
    /// The width taken by the star and the menu.
    static let actionsWidth: CGFloat = 92
    /// The lower edge of the pane, over which the lyrics or the rows fade out.
    static let paneFade: CGFloat = 64

    private static let margin: CGFloat = 24
    private static let sidewaysMargin: CGFloat = 12
    private static let uprightLyricsScale: CGFloat = 0.78
    /// Sideways, longer lines than this are hard to follow across the screen.
    private static let widestSidewaysColumn: CGFloat = 590
    private static let smallNameScale: CGFloat = 0.8
    private static let bigRadius: CGFloat = 16
    private static let smallRadius: CGFloat = 9

    /// Room for the buttons, clear of the Home indicator.
    private var usableHeight: CGFloat { max(1, size.height - bottomInset) }

    /// The lyrics' size in their own layout, which stays the same at every size of the pane. Sideways, the smaller
    /// words of the half pane show more lines than the full one has room for, so the taller of the two counts.
    var lyricsLayout: CGSize {
        let full = placement(.full).pane
        let half = placement(.half)
        let column = isSideways ? min(Self.widestSidewaysColumn, full.width) : full.width
        return CGSize(
            width: column + Self.lyricsLeading + Self.lyricsTrailing,
            height: max(full.height, half.pane.height / max(0.01, half.lyricsScale)))
    }

    /// The part of the lyrics' own layout that a pane of this size hides below its bottom edge.
    func hiddenLyricsHeight(_ size: NowPlayingStageSize, barHeight: CGFloat? = nil) -> CGFloat {
        let placement = placement(size == .cover ? .half : size, barHeight: barHeight)
        return max(0, lyricsLayout.height - placement.pane.height / max(0.01, placement.lyricsScale))
    }

    /// Up next is a list of ordinary rows, so it is laid out again at each size rather than scaled. The rows bring
    /// their own margins, which hang outside the pane so the rows line up with the name.
    func queueLayout(_ size: NowPlayingStageSize, barHeight: CGFloat? = nil) -> CGSize {
        let pane = placement(size == .cover ? .half : size, barHeight: barHeight).pane
        return CGSize(width: pane.width + Self.queueMargin * 2, height: pane.height)
    }

    /// The controls at the bottom of the full size.
    func barFrame(height: CGFloat) -> CGRect {
        let width = isSideways ? min(362, size.width) : size.width - Self.margin * 2
        let bottom = size.height - max(12, bottomInset - 8)
        return CGRect(x: (size.width - width) / 2, y: bottom - height, width: width, height: height)
    }

    /// `barHeight` is the height of the controls showing at the bottom of the full size; nil without them.
    func placement(_ stageSize: NowPlayingStageSize, barHeight: CGFloat?) -> NowPlayingStagePlacement {
        var placement = placement(stageSize)
        if stageSize == .full, let barHeight {
            // The lyrics end above the buttons rather than running on behind them.
            placement.pane.size.height = max(1, barFrame(height: barHeight).minY - placement.pane.minY)
        }
        return placement
    }

    /// How far the finger travels between two sizes.
    var travel: CGFloat { isSideways ? 330 : 260 }

    func placement(_ stageSize: NowPlayingStageSize) -> NowPlayingStagePlacement {
        isSideways ? sideways(stageSize) : upright(stageSize)
    }

    private func upright(_ stageSize: NowPlayingStageSize) -> NowPlayingStagePlacement {
        let margin = Self.margin
        let width = max(1, size.width - margin * 2)
        switch stageSize {
        case .full:
            let cover = CGRect(x: margin, y: 24, width: 60, height: 60)
            let name = CGRect(
                x: cover.maxX + 14, y: cover.midY - nameHeight * Self.smallNameScale / 2,
                width: max(1, size.width - margin - cover.maxX - 14), height: nameHeight * Self.smallNameScale)
            let top = max(cover.maxY, name.maxY) + 14
            return NowPlayingStagePlacement(
                cover: cover, coverRadius: Self.smallRadius, coverControls: 0, name: name,
                // Above the lyrics all the way here from under the big cover.
                nameBelow: NowPlayingStageNamePlace(
                    frame: CGRect(x: margin, y: top - 10 - nameHeight, width: width, height: nameHeight), opacity: 0),
                nameBeside: NowPlayingStageNamePlace(frame: name, scale: Self.smallNameScale, opacity: 1),
                pane: CGRect(x: margin, y: top, width: width, height: max(1, size.height - top)), lyricsScale: 1,
                paneOpacity: 1)
        case .half:
            // On a short phone the cover gives way first, so the lyrics keep a few lines.
            let side = min(width, usableHeight * 0.46)
            let cover = CGRect(x: (size.width - side) / 2, y: 26, width: side, height: side)
            let name = CGRect(x: margin, y: cover.maxY + 20, width: width, height: nameHeight)
            let top = name.maxY + 10
            return NowPlayingStagePlacement(
                cover: cover, coverRadius: Self.bigRadius, coverControls: 1, name: name,
                nameBelow: NowPlayingStageNamePlace(frame: name, opacity: 1), nameBeside: hiddenNameBeside(cover),
                pane: CGRect(x: margin, y: top, width: width, height: max(1, usableHeight - top)),
                lyricsScale: Self.uprightLyricsScale, paneOpacity: 1)
        case .cover:
            let side = min(size.width - 32, max(1, usableHeight - nameHeight - 120))
            let free = max(0, usableHeight - side - 30 - nameHeight)
            // A little above the middle, where a picture looks centered.
            let cover = CGRect(x: (size.width - side) / 2, y: max(26, free * 0.4), width: side, height: side)
            let half = upright(.half)
            let name = CGRect(x: margin, y: cover.maxY + 30, width: width, height: nameHeight)
            // The lyrics come in from the side, below the name all the way.
            return NowPlayingStagePlacement(
                cover: cover, coverRadius: Self.bigRadius, coverControls: 1, name: name,
                nameBelow: NowPlayingStageNamePlace(frame: name, opacity: 1), nameBeside: hiddenNameBeside(cover),
                pane: half.pane.offsetBy(dx: size.width * 0.5, dy: name.maxY + 10 - half.pane.minY),
                lyricsScale: half.lyricsScale, paneOpacity: 0)
        }
    }

    /// Upright, the name of the full size waits past the big cover's edge and follows that edge in.
    private func hiddenNameBeside(_ cover: CGRect) -> NowPlayingStageNamePlace {
        var place = upright(.full).nameBeside
        place.frame.origin.x = cover.maxX + 14
        place.opacity = 0
        return place
    }

    /// Sideways, the name is always beside the cover. The other one is where turning the phone leaves it.
    private func hiddenNameBelow(_ cover: CGRect) -> NowPlayingStageNamePlace {
        NowPlayingStageNamePlace(
            frame: CGRect(
                x: cover.minX, y: cover.maxY + 20, width: max(cover.width, Self.actionsWidth + 200), height: nameHeight
            ), opacity: 0)
    }

    private func sideways(_ stageSize: NowPlayingStageSize) -> NowPlayingStagePlacement {
        let margin = Self.sidewaysMargin
        let width = max(1, size.width - margin * 2)
        if stageSize == .full {
            let cover = CGRect(x: margin, y: 20, width: 52, height: 52)
            let name = CGRect(
                x: cover.maxX + 16, y: max(14, cover.midY - nameHeight / 2),
                width: max(1, size.width - margin - cover.maxX - 16), height: nameHeight)
            let top = max(cover.maxY, name.maxY) + 10
            return NowPlayingStagePlacement(
                cover: cover, coverRadius: Self.smallRadius, coverControls: 0, name: name,
                nameBelow: hiddenNameBelow(cover), nameBeside: NowPlayingStageNamePlace(frame: name, opacity: 1),
                pane: CGRect(x: margin, y: top, width: width, height: max(1, size.height - top)), lyricsScale: 1,
                paneOpacity: 1)
        }
        let side = min(max(1, usableHeight - 24 - 14), size.width * 0.47)
        let cover = CGRect(x: margin, y: 24, width: side, height: side)
        let x = cover.maxX + 36
        let column = max(1, size.width - margin - x)
        let fullColumn = min(Self.widestSidewaysColumn, width)
        let top = 24 + nameHeight + 10
        let pane = CGRect(x: x, y: top, width: column, height: max(1, usableHeight - top))
        let isHalf = stageSize == .half
        let name = CGRect(x: x, y: isHalf ? 24 : cover.midY - nameHeight / 2, width: column, height: nameHeight)
        return NowPlayingStagePlacement(
            cover: cover, coverRadius: Self.bigRadius, coverControls: 1, name: name,
            nameBelow: hiddenNameBelow(cover), nameBeside: NowPlayingStageNamePlace(frame: name, opacity: 1),
            pane: isHalf ? pane : pane.offsetBy(dx: column * 0.6, dy: name.maxY + 10 - pane.minY),
            lyricsScale: min(1, column / fullColumn), paneOpacity: isHalf ? 1 : 0)
    }
}

/// What a sideways drag on the player asks for when the finger lifts.
enum NowPlayingStageDrag {
    private static let pullDistance: CGFloat = 80
    private static let turnDistance: CGFloat = 90
    private static let flickDistance: CGFloat = 24
    private static let flickSpeed: CGFloat = 500

    /// Far enough, or a quick flick the same way.
    private static func commits(_ distance: CGFloat, velocity: CGFloat, needed: CGFloat) -> Bool {
        abs(distance) > needed
            || (abs(distance) > flickDistance && velocity * distance > 0 && abs(velocity) > flickSpeed)
    }

    /// The size a pull heads for: left makes the lyrics larger, right makes them smaller.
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
}
