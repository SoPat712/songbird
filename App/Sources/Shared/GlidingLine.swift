import SwiftUI

/// One line of text that shows all of itself by moving when it's longer than its place: it rests at its beginning, glides
/// to its end, rests there and glides back.
///
/// It moves only where one song is the subject, in the player and the small player. In a list several lines moving at once
/// would be restless. With Reduce Motion and at the accessibility text sizes it is an ordinary line that ends in "…".
struct GlidingLine: View {
    let text: String
    /// A line a little too long is set smaller, down to this share of its size, before it moves.
    var smallest: CGFloat = 1
    /// Goes on after a rest, or moves once for each text.
    var repeats = true
    /// Off for a line that nobody reads now, such as the next song's coming in under a swipe.
    var moves = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var widths = Widths()
    @State private var fits = true
    /// How far the line has moved, of how far it has to.
    @State private var glided: CGFloat = 0
    @State private var distance: CGFloat = 0

    /// Not observed: the place changes with every frame while the page is dragged, and the line is only drawn again
    /// when it begins or stops to fit.
    @MainActor
    private final class Widths {
        var text: CGFloat = 0
        var place: CGFloat = 0
    }

    private struct Ride: Equatable {
        let text: String
        let isRunning: Bool
    }

    private var isPlain: Bool { fits || reduceMotion || dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        GlidingLinePlace {
            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(isPlain ? smallest : 1)
                .opacity(isPlain ? 1 : 0)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            widths.place = $0
            measure()
        }
        .overlay(alignment: .leadingFirstTextBaseline) {
            if !isPlain {
                whole
                    .modifier(
                        GlidingLineWindow(
                            glided: glided, distance: distance, isMirrored: layoutDirection == .rightToLeft))
            }
        }
        .background(alignment: .leading) {
            whole
                .hidden()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    widths.text = $0
                    measure()
                }
        }
        .task(id: Ride(text: text, isRunning: moves && !isPlain && scenePhase == .active)) { await ride() }
    }

    private var whole: some View {
        Text(text).lineLimit(1).fixedSize()
    }

    private func measure() {
        let now = GlidingLinePlan.fits(text: widths.text, place: widths.place, smallest: smallest)
        if now != fits { fits = now }
    }

    private func ride() async {
        // A new song, or a place the line has begun to fit, starts at the beginning.
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            glided = 0
            distance = GlidingLinePlan(text: widths.text, place: widths.place).distance
        }
        guard moves, !isPlain, scenePhase == .active else { return }
        do {
            try await Task.sleep(for: .seconds(GlidingLinePlan.firstRest))
            repeat {
                let plan = GlidingLinePlan(text: widths.text, place: widths.place)
                distance = plan.distance
                withAnimation(plan.animation) { glided = plan.distance }
                try await Task.sleep(for: .seconds(plan.duration + GlidingLinePlan.restAtEnd))
                withAnimation(plan.animation) { glided = 0 }
                try await Task.sleep(for: .seconds(plan.duration + GlidingLinePlan.restAtStart))
            } while repeats
        } catch {
            // The next ride starts it over.
        }
    }
}

/// How far a line moves, how long that takes, and its rests.
struct GlidingLinePlan: Equatable {
    /// Points a second, at a reading pace.
    static let pace: CGFloat = 34
    static let firstRest: Double = 2
    static let restAtEnd: Double = 1.6
    static let restAtStart: Double = 8
    /// Room kept free at the end, so the last letter stands clear of the edge.
    static let clearance: CGFloat = 4

    let distance: CGFloat

    init(text: CGFloat, place: CGFloat) {
        distance = max(0, (text - place + Self.clearance).rounded(.up))
    }

    /// A short way takes longer than its length asks for: a twitch of a few points looks like a fault.
    var duration: Double { max(0.9, Double(distance / Self.pace)) }
    var animation: Animation { .timingCurve(0.3, 0, 0.7, 1, duration: duration) }

    /// Whether the line has its place to itself, set smaller where that is enough. Before both are known it does.
    static func fits(text: CGFloat, place: CGFloat, smallest: CGFloat) -> Bool {
        place <= 0 || text * smallest - place <= 0.75
    }
}

/// As wide as the line wants to be, and no wider than it's offered: cut by its last letters, a line would leave some of
/// its place empty.
private struct GlidingLinePlace: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let line = subviews.first else { return .zero }
        let whole = line.sizeThatFits(.unspecified)
        let width = min(whole.width, max(0, proposal.width ?? whole.width))
        return CGSize(width: width, height: whole.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// The part of a longer line that shows: soft at the ends where the line goes on, and clear where it begins and ends.
private struct GlidingLineWindow: ViewModifier, Animatable {
    var glided: CGFloat
    let distance: CGFloat
    let isMirrored: Bool
    private static let edge: CGFloat = 14

    nonisolated var animatableData: CGFloat {
        get { glided }
        set { glided = newValue }
    }

    func body(content: Content) -> some View {
        content
            .offset(x: isMirrored ? glided : -glided)
            // Without the smallest width the frame would grow to the whole line, over what stands beside it.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .mask {
                HStack(spacing: 0) {
                    side(hides: glided, from: .leading, to: .trailing)
                    Color.black
                    side(hides: distance - glided, from: .trailing, to: .leading)
                }
                // Letters reach above and below their line.
                .padding(.vertical, -6)
            }
    }

    /// The more of the line is behind an end, the softer that end, up to the edge's own width.
    private func side(hides hidden: CGFloat, from start: UnitPoint, to end: UnitPoint) -> some View {
        let clear = 1 - min(1, max(0, hidden / Self.edge))
        return LinearGradient(colors: [.black.opacity(clear), .black], startPoint: start, endPoint: end)
            .frame(width: Self.edge)
    }
}
