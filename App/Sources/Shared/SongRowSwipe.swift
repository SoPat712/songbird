import Foundation

/// The arithmetic of a swiped row, apart from the views so it can be tested: how far the row slides for a drag, when
/// a long swipe is armed, and where the row rests once the finger lifts. Offsets, drags and speeds are measured
/// toward the trailing edge: a positive offset has slid the row that way and shows the leading side's pills.
struct SongRowSwipePolicy: Equatable, Sendable {
    enum Side: Hashable, Sendable {
        case leading, trailing
    }

    /// Where a row settles when the finger lifts.
    enum Rest: Equatable, Sendable {
        case closed
        /// The side's pills stay showing.
        case open(Side)
        /// A long swipe: the side's first action runs and the row closes.
        case run(Side)
    }

    static let pillSpacing: CGFloat = 6
    /// The gap between the pills and the row's card, where the card reaches no further than the row itself.
    static let contentGap: CGFloat = 16
    static let minimumPillWidth: CGFloat = 48
    /// Apple Music's pills are about 60 points wide and 42 tall.
    static let maximumPillWidth: CGFloat = 62
    /// The share of the row one side's pills may take before they get narrower.
    static let pillShare: CGFloat = 0.56
    /// How far, as a share of the row, a long swipe goes before it runs the first action.
    static let fullSwipeShare: CGFloat = 0.5
    /// The detent for a long swipe is always at least this far past the open position, so the two stay different
    /// swipes and the row can be brought back across it.
    static let fullSwipeMargin: CGFloat = 30
    /// Once a long swipe is armed, this much of the way back keeps it: a finger resting on the line doesn't flicker.
    static let armedSlack: CGFloat = 12
    /// A flick this fast, in points a second, opens or closes the row from wherever it is.
    static let flickSpeed: CGFloat = 500
    /// A flick opens the row only once it has come at least this far.
    static let flickTravel: CGFloat = 24
    /// How much wider than tall a drag must be to count as sideways: within about 36 degrees of level.
    static let sidewaysRatio: CGFloat = 1.35

    /// Zero until the row has been measured; nothing slides before then.
    var rowWidth: CGFloat
    var leadingCount: Int
    var trailingCount: Int
    /// False when the side's first action can't run from a long swipe: it is disabled, or it removes something.
    var leadingFullSwipe = true
    var trailingFullSwipe = true
    /// How far the row's content sits from the pills on each side: further where the row's card reaches out over
    /// a margin (it holds the favorite star there).
    var leadingGap: CGFloat = SongRowSwipePolicy.contentGap
    var trailingGap: CGFloat = SongRowSwipePolicy.contentGap

    func gap(_ side: Side) -> CGFloat {
        side == .leading ? leadingGap : trailingGap
    }

    func count(_ side: Side) -> Int {
        side == .leading ? leadingCount : trailingCount
    }

    /// The side whose pills an offset shows.
    static func side(of offset: CGFloat) -> Side? {
        if offset > 0 { return .leading }
        if offset < 0 { return .trailing }
        return nil
    }

    /// One pill's width with the row open: Apple Music's size with one or two on a side, narrower with three or on a
    /// narrow row.
    func pillWidth(_ side: Side) -> CGFloat {
        let count = CGFloat(count(side))
        guard count > 0 else { return 0 }
        let room = rowWidth * Self.pillShare - gap(side) - Self.pillSpacing * (count - 1)
        return min(Self.maximumPillWidth, max(Self.minimumPillWidth, room / count))
    }

    /// How far the row sits from its place while a side's pills are open; 0 for a side with none.
    func revealWidth(_ side: Side) -> CGFloat {
        let count = CGFloat(count(side))
        guard count > 0 else { return 0 }
        return count * pillWidth(side) + Self.pillSpacing * (count - 1) + gap(side)
    }

    /// How far a long swipe goes before it is armed; nil for a side that has none.
    func fullSwipeDistance(_ side: Side) -> CGFloat? {
        guard rowWidth > 0, count(side) > 0, side == .leading ? leadingFullSwipe : trailingFullSwipe else { return nil }
        return min(rowWidth, max(rowWidth * Self.fullSwipeShare, revealWidth(side) + Self.fullSwipeMargin))
    }

    /// Where the row is for a drag that began with it at `start`. It follows the finger as far as its own width; a
    /// side with nothing to show gives a little and no more.
    func offset(start: CGFloat, translation: CGFloat) -> CGFloat {
        let wanted = start + translation
        guard wanted.isFinite else { return 0 }
        if wanted > 0 { return leadingCount > 0 ? min(wanted, rowWidth) : min(rowWidth, Self.give(wanted)) }
        if wanted < 0 { return trailingCount > 0 ? max(wanted, -rowWidth) : -min(rowWidth, Self.give(-wanted)) }
        return 0
    }

    /// The side whose first action a release would run now, if the row has gone far enough for a long swipe.
    func armed(at offset: CGFloat, wasArmed: Bool = false) -> Side? {
        guard let side = Self.side(of: offset), let distance = fullSwipeDistance(side) else { return nil }
        return abs(offset) >= distance - (wasArmed ? Self.armedSlack : 0) ? side : nil
    }

    /// Where the row goes when the finger lifts. Only how far it went runs an action, never how fast: a flick opens
    /// or closes the row, and otherwise it stays open from half the pills' width.
    func rest(offset: CGFloat, velocity: CGFloat, wasArmed: Bool = false) -> Rest {
        if let side = armed(at: offset, wasArmed: wasArmed) { return .run(side) }
        guard let side = Self.side(of: offset), count(side) > 0 else { return .closed }
        let toward: CGFloat = side == .leading ? 1 : -1
        let travelled = toward * offset
        let opening = toward * velocity
        if opening <= -Self.flickSpeed { return .closed }
        if opening >= Self.flickSpeed, travelled >= Self.flickTravel { return .open(side) }
        return travelled >= revealWidth(side) / 2 ? .open(side) : .closed
    }

    /// The row's offset at rest.
    func offset(at rest: Rest) -> CGFloat {
        switch rest {
        case .closed, .run: 0
        case .open(.leading): revealWidth(.leading)
        case .open(.trailing): -revealWidth(.trailing)
        }
    }

    /// Whether a drag is sideways enough to be a swipe on the row and not a scroll of the list. Where the finger
    /// is heading decides; a recognizer asked before it has a speed is judged by how far it has come.
    static func isSideways(translation: CGPoint, velocity: CGPoint) -> Bool {
        let heading = velocity == CGPoint.zero ? translation : velocity
        return abs(heading.x) > sidewaysRatio * abs(heading.y)
    }

    /// Whether a sideways drag heading `direction` (positive toward the trailing edge) has anything to do on a row
    /// at `offset`. A closed row follows only toward a side with pills; an open one follows either way, further
    /// open or closed.
    func accepts(direction: CGFloat, from offset: CGFloat) -> Bool {
        guard direction != 0 else { return false }
        if offset != 0 { return true }
        return direction > 0 ? leadingCount > 0 : trailingCount > 0
    }

    private static func give(_ distance: CGFloat) -> CGFloat {
        min(16, distance * 0.15)
    }
}

#if os(iOS)
import DesignSystem
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// One pill a swiped row shows. The row's owner resolves these, so the swipe knows nothing about songs.
struct SongRowSwipeButton: Identifiable {
    enum Style {
        /// A pill in the tint with a white glyph.
        case filled
        /// A dark pill with the glyph in the tint, as Apple Music draws Add to Library.
        case glyph
    }

    let id: String
    /// What VoiceOver calls the pill.
    let title: String
    let symbol: String
    let tint: Color
    var style = Style.filled
    /// A pill that can't run is drawn faded and doesn't take a tap or a long swipe.
    var isEnabled = true
    /// False for an action that shouldn't run from a long swipe, such as one that removes something.
    var allowsFullSwipe = true
    /// An action that removes something keeps its own warning color.
    var isDestructive = false
    let action: @MainActor () -> Void
}

extension View {
    /// Makes a row swipeable sideways, like Apple Music's.
    /// Swiping toward the trailing edge slides the row and shows `leading`'s pills in the space it leaves; the
    /// other way shows `trailing`'s. The first pill of a side sits at the screen's edge and is uncovered first; at
    /// a detent further out it springs over the others, and letting go there runs it (Apple Music's swipe).
    /// `leadingReach` is how far the row's card reaches past the row's leading edge: the width of the margin a
    /// favorite star stands in, so the star rides inside the card. `isEnabled` is fixed for the row's life: a row
    /// that never swipes carries none of this. `onBegin` runs as a swipe starts, for a row that loads something
    /// its pills need.
    func songRowSwipe(
        leading: [SongRowSwipeButton], trailing: [SongRowSwipeButton], isEnabled: Bool = true,
        leadingReach: CGFloat = 0, onBegin: @escaping @MainActor () -> Void = {}
    ) -> some View {
        modifier(
            SongRowSwipe(
                leading: leading, trailing: trailing, isEnabled: isEnabled, leadingReach: leadingReach, onBegin: onBegin
            ))
    }
}

/// Knows which row is open, so opening one closes the other, and a tap on any row closes the open one. Rows use the
/// shared one unless a page puts its own in the environment.
@MainActor
@Observable
final class SongRowSwipeCoordinator {
    static let shared = SongRowSwipeCoordinator()

    /// The row being swiped or resting open.
    private(set) var openRowID: UUID?

    func rowOpened(_ id: UUID) {
        if openRowID != id { openRowID = id }
    }

    func rowClosed(_ id: UUID) {
        if openRowID == id { openRowID = nil }
    }

    func closeAll() {
        if openRowID != nil { openRowID = nil }
    }
}

struct SongRowSwipe: ViewModifier {
    let leading: [SongRowSwipeButton]
    let trailing: [SongRowSwipeButton]
    var isEnabled = true
    /// How far the card reaches past the row's leading edge, over the margin its star stands in.
    var leadingReach: CGFloat = 0
    var onBegin: @MainActor () -> Void = {}
    @Environment(SongRowSwipeCoordinator.self) private var scopedCoordinator: SongRowSwipeCoordinator?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var id = UUID()
    /// How far the row has slid toward the trailing edge; negative toward the leading one.
    @State private var offset: CGFloat = 0
    /// The offset when the finger went down; nil with no finger on the row.
    @State private var dragStart: CGFloat?
    /// The side whose first action a release would run now.
    @State private var armed: SongRowSwipePolicy.Side?
    /// Measured as a swipe starts, so rows scrolling by measure nothing.
    @State private var rowWidth: CGFloat = 0
    /// How far the row stands in from the list's own edges, on its leading and trailing side.
    @State private var margins = SongRowSwipeMargins()
    /// Where on screen the row was when the list first moved under it while open.
    @State private var openedAtY: CGFloat?
    /// The drag has the pills fully in view, for the tick as they get there.
    @State private var pillsAreOpen = false
    /// The side whose pills are on screen, kept until the row is home again: taken from the offset alone, the
    /// pills and the card vanished the moment the row was told to go back, while it was still sliding.
    @State private var visibleSide: SongRowSwipePolicy.Side?
    /// The pills as they were when the row was told to go back, shown until it is home. Running one can change what the
    /// row offers: with the first song queued Play Last takes Play Next's place, and the purple pill turned orange while
    /// it was still sliding away.
    @State private var closingPills: SongRowSwipePillSet?

    private var coordinator: SongRowSwipeCoordinator { scopedCoordinator ?? .shared }

    private var policy: SongRowSwipePolicy {
        let leading = buttons(.leading)
        let trailing = buttons(.trailing)
        return SongRowSwipePolicy(
            rowWidth: rowWidth, leadingCount: leading.count, trailingCount: trailing.count,
            leadingFullSwipe: leading.first.map { $0.isEnabled && $0.allowsFullSwipe } ?? false,
            trailingFullSwipe: trailing.first.map { $0.isEnabled && $0.allowsFullSwipe } ?? false,
            leadingGap: cardReach(.leading) + SongRowSwipeMetrics.cardGap + edgeInset(.leading),
            trailingGap: cardReach(.trailing) + SongRowSwipeMetrics.cardGap + edgeInset(.trailing)
        )
    }

    /// How far a side's pills stand in from the row's own edge, so they keep a margin to the screen's. A row that
    /// reaches the edge of its list had its pills against the edge of the screen;
    /// one that already stands in from it needs nothing more.
    private func edgeInset(_ side: SongRowSwipePolicy.Side) -> CGFloat {
        max(0, SongRowSwipeMetrics.edgeMargin - (side == .leading ? margins.leading : margins.trailing))
    }

    private func cardReach(_ side: SongRowSwipePolicy.Side) -> CGFloat {
        side == .leading ? max(SongRowSwipeMetrics.cardOutset, leadingReach) : SongRowSwipeMetrics.cardOutset
    }

    /// No overshoot with Reduce Motion.
    private var settleAnimation: Animation {
        reduceMotion ? .spring(duration: 0.3, bounce: 0) : .spring(duration: 0.38, bounce: 0.22)
    }

    func body(content: Content) -> some View {
        if isEnabled {
            swipeable(content)
        } else {
            content
        }
    }

    private func swipeable(_ content: Content) -> some View {
        let rows = self.coordinator
        let policy = self.policy
        let isSwiped = offset != 0 || dragStart != nil || visibleSide != nil
        return
            content
            // Nothing in a sliding or open row is pressed: a tap on it closes it instead.
            .allowsHitTesting(!isSwiped)
            .overlay {
                // While any row is open, a tap on this one closes that one and does nothing else.
                if rows.openRowID != nil { tapCatcher }
            }
            .background {
                if isSwiped { card }
            }
            .offset(x: offset)
            .background(alignment: .leading) {
                if offset > 0 || visibleSide == .leading { pills(.leading) }
            }
            .background(alignment: .trailing) {
                if offset < 0 || visibleSide == .trailing { pills(.trailing) }
            }
            .background {
                if isSwiped {
                    Color.clear
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: {
                            rowWidth = $0
                        }
                        .onGeometryChange(for: SongRowSwipeMargins.self) { [layoutDirection] proxy in
                            // Outside a list there is no edge to keep away from.
                            guard let list = proxy.bounds(of: .scrollView) else { return SongRowSwipeMargins() }
                            let left = max(0, -list.minX)
                            let right = max(0, list.maxX - proxy.size.width)
                            return layoutDirection == .rightToLeft
                                ? SongRowSwipeMargins(leading: right, trailing: left)
                                : SongRowSwipeMargins(leading: left, trailing: right)
                        } action: {
                            margins = $0
                        }
                }
            }
            .gesture(
                SongRowSwipePan(
                    isRightToLeft: layoutDirection == .rightToLeft,
                    accepts: { direction in policy.accepts(direction: direction, from: offset) },
                    handle: handle
                )
            )
            .onChange(of: rows.openRowID) { _, open in
                // Another row opened, or a tap or a scroll closed them all.
                if open != id, offset != 0, dragStart == nil { settle(.closed) }
            }
            .onDisappear {
                rows.rowClosed(id)
                dragStart = nil
                armed = nil
                closingPills = nil
                offset = 0
            }
    }

    /// The rounded grey card Apple Music draws a swiped row as. It reaches a little past the row on each side.
    private var card: some View {
        SongRowSwipeCard()
            .fill(Color(.systemGray5))
            .padding(.leading, -cardReach(.leading))
            .padding(.trailing, -cardReach(.trailing))
            .opacity(min(1, abs(offset) / SongRowSwipeMetrics.cardFadeDistance))
            .accessibilityHidden(true)
    }

    /// Lies over the row while a row is open. On the open row it moves with it, so the pills stay clear, and it
    /// watches for the list scrolling under it.
    private var tapCatcher: some View {
        Color.clear
            .contentShape(.rect)
            .onTapGesture { coordinator.closeAll() }
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .global).minY
            } action: {
                rowMoved(to: $0)
            }
            .accessibilityHidden(true)
    }

    private func pills(_ side: SongRowSwipePolicy.Side) -> some View {
        let policy = self.policy
        // The pills are drawn from where the row is at each frame, also while it springs home or to its open
        // place after the finger lets go. Given only where it would come to rest, they kept their size and the row
        // slid back over them (on Apple Music the pill shrinks, and its width
        // follows the bounce back).
        return SongRowSwipeTravel(revealed: side == .leading ? offset : -offset) { revealed in
            SongRowSwipePills(
                buttons: buttons(side), side: side, revealed: max(0, revealed), pillWidth: policy.pillWidth(side),
                gap: policy.gap(side), openWidth: policy.revealWidth(side),
                fullSwipeDistance: policy.fullSwipeDistance(side), isArmed: armed == side
            ) { button in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                settle(.closed)
                button.action()
            }
            .padding(side == .leading ? .leading : .trailing, edgeInset(side))
        }
    }

    private func buttons(_ side: SongRowSwipePolicy.Side) -> [SongRowSwipeButton] {
        let current = closingPills ?? SongRowSwipePillSet(leading: leading, trailing: trailing)
        return side == .leading ? current.leading : current.trailing
    }

    private func handle(_ event: SongRowSwipePan.Event) {
        switch event {
        case .began:
            // A row caught on its way back offers what it can do now.
            closingPills = nil
            dragStart = offset
            openedAtY = nil
            pillsAreOpen = SongRowSwipePolicy.side(of: offset).map { abs(offset) >= policy.revealWidth($0) } ?? false
            // Closes any other open row.
            coordinator.rowOpened(id)
            onBegin()
        case .changed(let translation):
            guard let dragStart else { return }
            let policy = self.policy
            let moved = policy.offset(start: dragStart, translation: translation)
            // The row stays under the finger, even one caught on its way back.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                offset = moved
                if let side = SongRowSwipePolicy.side(of: moved), visibleSide != side { visibleSide = side }
            }
            // What the hand is told: a tick as the pills come fully into view, a firmer one as a long swipe arms,
            // and a light one if it is taken back.
            let isOpen = SongRowSwipePolicy.side(of: moved).map { abs(moved) >= policy.revealWidth($0) } ?? false
            if isOpen != pillsAreOpen {
                pillsAreOpen = isOpen
                if isOpen { UISelectionFeedbackGenerator().selectionChanged() }
            }
            let side = policy.armed(at: moved, wasArmed: armed != nil)
            guard side != armed else { return }
            UIImpactFeedbackGenerator(style: side != nil ? .rigid : .light).impactOccurred()
            // In an animation of its own, apart from the drag's unanimated step above: the first pill springs
            // over the others at the detent and back when the row is brought back.
            withAnimation(reduceMotion ? SongbirdMotion.quickOut : .spring(duration: 0.36, bounce: 0.3)) {
                armed = side
            }
        case .ended(let translation, let velocity):
            guard let dragStart else { return }
            let policy = self.policy
            let rest = policy.rest(
                offset: policy.offset(start: dragStart, translation: translation), velocity: velocity,
                wasArmed: armed != nil
            )
            settle(rest)
            if case .run(let side) = rest, let first = buttons(side).first, first.isEnabled {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                first.action()
            }
        case .cancelled:
            // The system took the touch away: the row closes, and a long swipe cut short runs nothing.
            guard dragStart != nil else { return }
            settle(.closed)
        }
    }

    /// Brings the row to rest and tells the other rows. Running a long swipe's action is the caller's job.
    private func settle(_ rest: SongRowSwipePolicy.Rest) {
        let target = policy.offset(at: rest)
        if case .open = rest {
            closingPills = nil
        } else {
            closingPills = SongRowSwipePillSet(leading: buttons(.leading), trailing: buttons(.trailing))
        }
        dragStart = nil
        openedAtY = nil
        var animation = settleAnimation
        if case .run = rest {
            // The action has run: the row eases home with its pill still spread over the others, which only lets
            // go once it is there (it used to snap back after
            // adding to the queue).
            animation = reduceMotion ? SongbirdMotion.quickOut : .smooth(duration: 0.6)
        } else if armed != nil {
            armed = nil
        }
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            offset = target
        } completion: {
            // Home, and not caught again on the way.
            guard offset == 0, dragStart == nil else { return }
            visibleSide = nil
            armed = nil
            closingPills = nil
        }
        if case .open = rest {
            coordinator.rowOpened(id)
        } else {
            coordinator.rowClosed(id)
        }
    }

    /// Scrolling closes an open row: once the list has carried it a few points from where it was.
    private func rowMoved(to y: CGFloat) {
        guard coordinator.openRowID == id, dragStart == nil, offset != 0 else { return }
        guard let anchor = openedAtY else {
            openedAtY = y
            return
        }
        if abs(y - anchor) > SongRowSwipeMetrics.scrollClose { coordinator.closeAll() }
    }
}

/// Both sides' pills at one moment.
private struct SongRowSwipePillSet {
    let leading: [SongRowSwipeButton]
    let trailing: [SongRowSwipeButton]
}

/// The swiped row's card, rounded like the pills beside it: a pill is a capsule, and the card stands a little past
/// it above and below, so its corners take the pill's radius plus that much and the two curves run side by side,
/// as Apple Music's do. It was a fixed 16 points next to pills of 22,
/// so the roundness didn't match.
private struct SongRowSwipeCard: Shape {
    func path(in rect: CGRect) -> Path {
        let pillHeight = min(
            SongRowSwipeMetrics.maximumPillHeight, max(0, rect.height - 2 * SongRowSwipeMetrics.pillInset))
        let radius = min(rect.height / 2, pillHeight / 2 + SongRowSwipeMetrics.pillInset)
        return Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
    }
}

private enum SongRowSwipeMetrics {
    static let cardOutset: CGFloat = 8
    /// What shows between the pills and the card.
    static let cardGap: CGFloat = 8
    /// The card fades in over the first of the row's travel.
    static let cardFadeDistance: CGFloat = 28
    /// The pills stand this far in from the row's top and bottom.
    static let pillInset: CGFloat = 4
    /// Apple Music's pill height; a shorter row gets shorter pills.
    static let maximumPillHeight: CGFloat = 44
    static let glyphSize: CGFloat = 20
    static let scrollClose: CGFloat = 6
    /// The least the pills stand in from the edge of the list, which on a phone is the edge of the screen.
    static let edgeMargin: CGFloat = 16
}

/// How far a row stands in from its list's edges. Until it is measured, far enough.
private struct SongRowSwipeMargins: Equatable {
    var leading = SongRowSwipeMetrics.edgeMargin
    var trailing = SongRowSwipeMetrics.edgeMargin
}

/// One side's pills, Apple Music's way. They stand at the screen's edge,
/// the first action outermost, and the sliding row uncovers them one at a time. A pill is always as big as the room
/// the row has left it, whole in shape: it grows as the row uncovers it and shrinks as the row comes home, by one
/// rule with a finger on the row and without. It used to stand whole behind the row's card under the finger and
/// take the room's width the moment the finger lifted, which showed as a jump on every release
/// (seen frame by frame in the simulator). At a detent further out
/// the first pill springs over the others to say what letting go will do, and springs back if the row is brought
/// back across it.
private struct SongRowSwipePills: View {
    let buttons: [SongRowSwipeButton]
    let side: SongRowSwipePolicy.Side
    /// How far the row has slid away from this side.
    let revealed: CGFloat
    /// One pill's width.
    let pillWidth: CGFloat
    /// What stays clear between the pills and the row's content.
    let gap: CGFloat
    /// How far the row sits from its place with the pills open, and how far out the detent is (nil with none).
    let openWidth: CGFloat
    let fullSwipeDistance: CGFloat?
    /// Past the detent: a release runs the first action.
    let isArmed: Bool
    let run: @MainActor (SongRowSwipeButton) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let spacing = SongRowSwipePolicy.pillSpacing
        let room = max(0, revealed - gap)
        let edge: Alignment = side == .leading ? .leading : .trailing
        // Past the open position the first pill takes up the room the row leaves, so no gap opens beside the
        // pills, and the others dim the nearer the detent comes (as on Apple Music).
        let extra = max(0, revealed - openWidth)
        let nearing = fullSwipeDistance.map { $0 > openWidth ? min(1, extra / ($0 - openWidth)) : 0 } ?? 0
        ZStack(alignment: edge) {
            HStack(spacing: spacing) {
                ForEach(Array(ordered.enumerated()), id: \.element.id) { index, button in
                    // Counted from the screen's edge: the first action is uncovered first.
                    let place = side == .leading ? index : ordered.count - 1 - index
                    let shown = Self.shown(room: room, place: place, pillWidth: pillWidth, spacing: spacing)
                    // Drawn whole and scaled down to the room it has, so it is never under the row's card and
                    // never squeezed: its size follows the row out and home, as on Apple Music.
                    let whole = pillWidth + (place == 0 ? extra : 0)
                    let left = max(0, room - CGFloat(place) * (pillWidth + spacing))
                    pill(button, isFirst: place == 0)
                        .frame(width: whole)
                        .scaleEffect(reduceMotion ? 1 : shown)
                        .frame(width: min(whole, left))
                        .opacity(isArmed ? 0 : Double(shown) * (place == 0 ? 1 : Double(1 - 0.6 * nearing)))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            if let first = buttons.first {
                // Never wider than the room the row leaves: after a long swipe has run, the spread pill follows
                // the row all the way home instead of being slid over.
                let left = Self.shown(room: room, place: 0, pillWidth: pillWidth, spacing: spacing)
                SongRowSwipeSpread(
                    progress: isArmed ? 1 : 0, from: pillWidth + extra, to: max(room, pillWidth),
                    pillWidth: pillWidth, fill: Self.fill(first, isFirst: true), symbol: first.symbol,
                    glyphColor: Self.glyphColor(first, isFirst: true), isLeading: side == .leading
                )
                // On the last of the way home it shrinks and fades as a single pill does.
                .scaleEffect(reduceMotion ? 1 : left)
                .frame(width: room < pillWidth ? room : nil)
                .opacity(Double(left))
            }
        }
        .frame(width: room, alignment: edge)
        .padding(.vertical, SongRowSwipeMetrics.pillInset)
        .frame(maxHeight: SongRowSwipeMetrics.maximumPillHeight + 2 * SongRowSwipeMetrics.pillInset)
    }

    /// In the order chosen, starting from the screen's edge.
    private var ordered: [SongRowSwipeButton] {
        side == .leading ? buttons : buttons.reversed()
    }

    private func pill(_ button: SongRowSwipeButton, isFirst: Bool) -> some View {
        Button {
            run(button)
        } label: {
            Capsule(style: .continuous)
                .fill(Self.fill(button, isFirst: isFirst))
                // Held in one pill's width at the screen's edge: the first pill stretches as the row goes further,
                // and its glyph stays put, as in Apple Music.
                .overlay(alignment: side == .leading ? .leading : .trailing) {
                    Image(systemName: button.symbol)
                        .font(.system(size: SongRowSwipeMetrics.glyphSize, weight: .semibold))
                        .foregroundStyle(Self.glyphColor(button, isFirst: isFirst))
                        .frame(width: pillWidth)
                        .accessibilityHidden(true)
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(!button.isEnabled)
        .opacity(button.isEnabled ? 1 : 0.6)
        .accessibilityLabel(button.title)
    }

    /// Songbird's own colors, not Apple Music's (a first set of ten different tints looked
    /// bad): the side's first action, the one a long swipe runs, is the
    /// accent; the others are quiet, with the accent on their glyphs. One that removes something stays red.
    /// Play Last and Play Next always wear Apple Music's colors, first or not, so each reads the same everywhere.
    static func fill(_ button: SongRowSwipeButton, isFirst: Bool) -> Color {
        if button.isDestructive { return .red }
        if keepsOwnColor(button) { return button.tint }
        return isFirst ? SongbirdColor.accent : Color(.systemGray4)
    }

    static func glyphColor(_ button: SongRowSwipeButton, isFirst: Bool) -> Color {
        if button.isDestructive || keepsOwnColor(button) { return .white }
        return isFirst ? SongbirdColor.onAccent : SongbirdColor.accent
    }

    private static func keepsOwnColor(_ button: SongRowSwipeButton) -> Bool {
        button.id == "playLast" || button.id == "playNext"
    }

    /// How much of the pill `place` steps in from the screen's edge has room to show, from 0 to 1.
    private static func shown(room: CGFloat, place: Int, pillWidth: CGFloat, spacing: CGFloat) -> CGFloat {
        guard pillWidth > 0 else { return 0 }
        return min(1, max(0, (room - CGFloat(place) * (pillWidth + spacing)) / pillWidth))
    }
}

/// Hands the pills the row's travel frame by frame. The row's offset is animated when the finger lets go; a view
/// that only took the value would be drawn once, for where the row comes to rest.
private struct SongRowSwipeTravel<Content: View>: View, Animatable, Sendable {
    /// How far the row has slid away from the pills' side; below zero while a spring carries it past home.
    var revealed: CGFloat
    let content: @MainActor (CGFloat) -> Content

    nonisolated var animatableData: CGFloat {
        get { revealed }
        set { revealed = newValue }
    }

    var body: some View {
        content(revealed)
    }
}

/// The first pill spreading over the others at the detent. Its progress is animated on its own (the row's owner
/// changes `isArmed` inside an animation), so it springs out and back while the row, and with it the two widths
/// here, keeps following the finger frame by frame. Driving the width straight from the drag and the detent together
/// cut the spring off at its first frame: every later frame of the drag set the width again without animation, and
/// the pill snapped.
private struct SongRowSwipeSpread: View, Animatable, Sendable {
    /// 0 with the pills side by side, 1 with the first over all of them.
    var progress: CGFloat
    /// The first pill's width before the detent, and the whole space it spreads over.
    let from: CGFloat
    let to: CGFloat
    let pillWidth: CGFloat
    let fill: Color
    let symbol: String
    let glyphColor: Color
    /// The pills stand at the leading edge, with the row to their right.
    let isLeading: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let width = max(0, from + (max(from, to) - from) * progress)
        let share = min(1, max(0, progress))
        // The glyph stays where it stood in the first pill, at the screen's edge, while the pill spreads, as in
        // Apple Music; the haptic at the detent says the swipe is armed. It rode out to the row's end before.
        Capsule(style: .continuous)
            .fill(fill)
            .frame(width: width)
            .overlay(alignment: isLeading ? .leading : .trailing) {
                Image(systemName: symbol)
                    .font(.system(size: SongRowSwipeMetrics.glyphSize, weight: .semibold))
                    .foregroundStyle(glyphColor)
                    .frame(width: pillWidth)
                    .accessibilityHidden(true)
            }
            // In at once, so the spread is seen from its first frame; it starts exactly over the first pill.
            .opacity(Double(min(1, share * 8)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The sideways pan under a swipeable row. It is a UIKit recognizer so it can settle with the list's scrolling and
/// the page's swipe back before any of them starts, which a SwiftUI drag can't.
private struct SongRowSwipePan: UIGestureRecognizerRepresentable {
    enum Event {
        case began
        /// How far the finger has come since the swipe began, toward the trailing edge.
        case changed(CGFloat)
        case ended(translation: CGFloat, velocity: CGFloat)
        case cancelled
    }

    let isRightToLeft: Bool
    /// Whether a sideways drag heading that way (positive toward the trailing edge) has anything to do.
    let accepts: @MainActor (CGFloat) -> Bool
    let handle: @MainActor (Event) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> SongRowSwipePanRecognizer {
        let recognizer = SongRowSwipePanRecognizer(target: nil, action: nil)
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        context.coordinator.isRightToLeft = isRightToLeft
        context.coordinator.accepts = accepts
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: SongRowSwipePanRecognizer, context: Context) {
        context.coordinator.isRightToLeft = isRightToLeft
        context.coordinator.accepts = accepts
    }

    func handleUIGestureRecognizerAction(_ recognizer: SongRowSwipePanRecognizer, context: Context) {
        guard let view = recognizer.view else { return }
        let toward: CGFloat = isRightToLeft ? -1 : 1
        switch recognizer.state {
        case .began:
            // The row starts from under the finger, not from the few points a pan waits before it begins.
            recognizer.setTranslation(.zero, in: view)
            handle(.began)
        case .changed:
            handle(.changed(toward * recognizer.translation(in: view).x))
        case .ended:
            handle(
                .ended(
                    translation: toward * recognizer.translation(in: view).x,
                    velocity: toward * recognizer.velocity(in: view).x
                ))
        case .cancelled, .failed:
            handle(.cancelled)
        default:
            break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isRightToLeft = false
        var accepts: @MainActor (CGFloat) -> Bool = { _ in false }
        /// The lists this row has been touched in.
        private let scrollViews = NSHashTable<UIScrollView>.weakObjects()

        /// Begins only for a mostly sideways drag toward a side that has something to show.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            // A list still moving under the finger keeps the touch.
            guard !scrollViews.allObjects.contains(where: { $0.isDragging || $0.isDecelerating }) else { return false }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)
            guard SongRowSwipePolicy.isSideways(translation: translation, velocity: velocity) else { return false }
            let heading = velocity.x != 0 ? velocity.x : translation.x
            let begins = accepts((isRightToLeft ? -1 : 1) * heading)
            Self.trace("row pan \(begins ? "begins" : "declines"), heading \(Int(heading))")
            return begins
        }

        /// `-SongbirdDebugRowSwipeTrace`: says on stderr what the row's pan decided about other gestures.
        static func trace(_ message: @autoclosure () -> String) {
            #if DEBUG
            guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugRowSwipeTrace") else { return }
            FileHandle.standardError.write(Data("ROWSWIPE \(message())\n".utf8))
            #endif
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if let scrollView = otherGestureRecognizer.view as? UIScrollView,
                otherGestureRecognizer === scrollView.panGestureRecognizer
            {
                scrollViews.add(scrollView)
                // A list at rest waits for this pan, so a sideways drag never scrolls it; the pan gives up on an
                // up-or-down drag before the list would have started (see the recognizer). A list already moving
                // doesn't wait: catching it and scrolling on stays as it was.
                return !(scrollView.isDragging || scrollView.isDecelerating)
            }
            // iOS 26 goes back with a swipe anywhere on a pushed page. That swipe waits for a row with something
            // to show for it: leading pills, or an open row to close. The swipe in from the screen's edge is left
            // to go back, below.
            if Self.backSwipe(otherGestureRecognizer) == .fromAnywhere {
                Self.trace("the swipe back from anywhere waits: \(accepts(1))")
                return accepts(1)
            }
            return false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // A swipe in from the screen's edge still goes back. It fails at once for a touch that starts anywhere
            // else, so the row doesn't wait on it.
            Self.backSwipe(otherGestureRecognizer) == .fromEdge
        }

        private enum BackSwipe {
            case fromEdge, fromAnywhere
        }

        /// Which of a navigation controller's swipes back a recognizer is, told by which one it is and not by its
        /// class: both are the same edge-pan class, so asking "is it an edge pan?" took iOS 26's swipe from
        /// anywhere for the edge's and let it through. On every pushed page a song swiped to the right went back
        /// instead of showing Play Last (seen mid-swipe on the simulator).
        private static func backSwipe(_ recognizer: UIGestureRecognizer) -> BackSwipe? {
            var responder: UIResponder? = recognizer.view
            while let current = responder {
                if let navigation = current as? UINavigationController {
                    if recognizer === navigation.interactiveContentPopGestureRecognizer { return .fromAnywhere }
                    if recognizer === navigation.interactivePopGestureRecognizer { return .fromEdge }
                }
                responder = current.next
            }
            return nil
        }
    }
}

/// A pan that gives up as soon as a drag heads up or down, a few points before a list starts to scroll. The list
/// waits for this pan to fail (see the delegate), so giving up early is what keeps scrolling from starting late.
@MainActor
private final class SongRowSwipePanRecognizer: UIPanGestureRecognizer {
    /// Less than the distance a list waits before it scrolls.
    private static let verticalGiveUp: CGFloat = 4
    private var start: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if start == nil { start = touches.first?.location(in: nil) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard state == .possible, let start, let now = touches.first?.location(in: nil) else { return }
        let across = abs(now.x - start.x)
        let along = abs(now.y - start.y)
        if along >= Self.verticalGiveUp, along > across { state = .failed }
    }

    override func reset() {
        super.reset()
        start = nil
    }
}
#endif
