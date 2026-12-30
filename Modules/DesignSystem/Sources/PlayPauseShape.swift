import SwiftUI

/// Two matching polygons that interpolate between a play triangle and pause bars.
public struct PlayPauseShape: Shape {
    /// The morph position: `0` is play and `1` is pause. Drawing clamps to this range.
    public var progress: CGFloat

    /// Creates a shape at the given morph position.
    public init(progress: CGFloat) {
        self.progress = progress
    }

    /// Interpolates the morph position during animations.
    public var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    /// Scales both polygons into the rectangle with play's optical centering offset.
    public func path(in rect: CGRect) -> Path {
        let progress = min(max(progress, 0), 1)
        let opticalOffset = 0.06 * rect.width * (1 - progress)
        var path = Path()

        for polygonIndex in Self.playPolygons.indices {
            let play = Self.playPolygons[polygonIndex]
            let pause = Self.pausePolygons[polygonIndex]
            for vertexIndex in play.indices {
                let start = play[vertexIndex]
                let end = pause[vertexIndex]
                let point = CGPoint(
                    x: rect.minX + (start.x + (end.x - start.x) * progress) * rect.width + opticalOffset,
                    y: rect.minY + (start.y + (end.y - start.y) * progress) * rect.height
                )
                if vertexIndex == 0 {
                    path.move(to: point)
                } else {
                    path.addLine(to: point)
                }
            }
            path.closeSubpath()
        }

        return path
    }

    private static let playPolygons: [[CGPoint]] = [
        [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.5, y: 0.75), CGPoint(x: 0, y: 1)],
        [CGPoint(x: 0.5, y: 0.25), CGPoint(x: 1, y: 0.5), CGPoint(x: 1, y: 0.5), CGPoint(x: 0.5, y: 0.75)],
    ]

    private static let pausePolygons: [[CGPoint]] = [
        // Narrow bars with a wide gap: the rounding stroke thickens each bar, so the drawn glyph
        // ends up close to SF Symbols' pause proportions (bars slightly wider than the gap).
        [CGPoint(x: 0.10, y: 0), CGPoint(x: 0.30, y: 0), CGPoint(x: 0.30, y: 1), CGPoint(x: 0.10, y: 1)],
        [CGPoint(x: 0.70, y: 0), CGPoint(x: 0.90, y: 0), CGPoint(x: 0.90, y: 1), CGPoint(x: 0.70, y: 1)],
    ]
}

/// A decorative transport glyph that follows its surrounding foreground style.
public struct PlayPauseGlyph: View {
    private let isPlaying: Bool
    private let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Creates a glyph using the point size of the transport symbol it replaces.
    public init(isPlaying: Bool, size: CGFloat) {
        self.isPlaying = isPlaying
        self.size = size
    }

    /// Draws the morph, or cross-fades its endpoints when Reduce Motion is enabled.
    public var body: some View {
        Group {
            if reduceMotion {
                ZStack {
                    glyph(progress: 0)
                        .opacity(isPlaying ? 0 : 1)
                    glyph(progress: 1)
                        .opacity(isPlaying ? 1 : 0)
                }
                .animation(.easeInOut(duration: 0.15), value: isPlaying)
            } else {
                glyph(progress: isPlaying ? 1 : 0)
                    // Critically damped: a soft, unhurried morph with no overshoot.
                    .animation(.spring(response: 0.42, dampingFraction: 0.92), value: isPlaying)
            }
        }
        .accessibilityHidden(true)
    }

    private func glyph(progress: CGFloat) -> some View {
        let height = 0.72 * size
        let rounding = 0.10 * height
        // The shape is inset by half the stroke so the rounded glyph keeps the same outer size.
        return RoundedPlayPauseShape(progress: progress, rounding: rounding)
            .fill(.foreground)
            .padding(rounding / 2)
            .frame(width: 0.86 * height, height: height)
    }
}

/// The shape and a round-joined stroke around it, which softens every corner, as one outline. Drawn one over the
/// other they showed as an inner frame wherever the glyph was faint.
private struct RoundedPlayPauseShape: Shape {
    var progress: CGFloat
    let rounding: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let path = PlayPauseShape(progress: progress).path(in: rect)
        return path.union(path.strokedPath(StrokeStyle(lineWidth: rounding, lineJoin: .round)))
    }
}

private struct PlayPauseGlyphPreview: View {
    @State private var isPlaying = false

    var body: some View {
        VStack(spacing: 24) {
            HStack(spacing: 24) {
                PlayPauseGlyph(isPlaying: false, size: 16)
                PlayPauseGlyph(isPlaying: true, size: 24)
                PlayPauseGlyph(isPlaying: false, size: 44)
                PlayPauseGlyph(isPlaying: true, size: 44)
            }
            Button {
                isPlaying.toggle()
            } label: {
                PlayPauseGlyph(isPlaying: isPlaying, size: 44)
                    .frame(width: 64, height: 64)
                    .background(.quaternary, in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
        }
        .padding(24)
    }
}

#Preview("Play and pause glyphs") {
    PlayPauseGlyphPreview()
}

extension View {
    /// While a song waits for its audio, a thin arc circles the play/pause glyph, which stays solid (fading it
    /// to an outline looked broken). It shows after half a second, so a quick start never flashes it.
    public func waitingRing(_ isWaiting: Bool) -> some View {
        modifier(WaitingRing(isWaiting: isWaiting, rest: EmptyView()))
    }

    /// The same arc as wide as the ring that is there the rest of the time, and in its place.
    public func waitingRing(
        _ isWaiting: Bool, side: CGFloat, lineWidth: CGFloat, @ViewBuilder insteadOf rest: () -> some View
    ) -> some View {
        modifier(WaitingRing(isWaiting: isWaiting, side: side, lineWidth: lineWidth, rest: rest()))
    }
}

private struct WaitingRing<Rest: View>: ViewModifier {
    let isWaiting: Bool
    /// Without one it is measured from the glyph.
    var side: CGFloat?
    var lineWidth: CGFloat = 2
    let rest: Rest
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isShown {
                    GeometryReader { geometry in
                        let side = side ?? max(geometry.size.width, geometry.size.height) * 1.75
                        WaitingArc(lineWidth: lineWidth)
                            .frame(width: side, height: side)
                            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                } else {
                    rest
                        .frame(width: side, height: side)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .task(id: isWaiting) {
                guard isWaiting else {
                    withAnimation(.easeOut(duration: 0.2)) { isShown = false }
                    return
                }
                // A wait that ends in the same moment cancels this too late for the sleep to throw, and the ring then
                // came after it had been taken away, for the rest of the song.
                guard (try? await Task.sleep(for: .milliseconds(500))) != nil, !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.25)) { isShown = true }
            }
    }
}

/// A bright arc going round once a second, over a faint full track where one is asked for; with Reduce Motion the arc
/// holds still.
///
/// Track and arc are one drawing. As a shape of its own that turned with every frame, the arc stayed behind when its
/// surroundings moved: beside its track, in the small player as that shrank into the row of tabs.
public struct WaitingArc: View {
    private let lineWidth: CGFloat
    private let hasTrack: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(lineWidth: CGFloat = 2, hasTrack: Bool = true) {
        self.lineWidth = lineWidth
        self.hasTrack = hasTrack
    }

    public var body: some View {
        FrameTimeline(paused: reduceMotion) { date in
            let turn = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            Canvas { context, size in
                let circle = CGRect(origin: .zero, size: size).insetBy(dx: lineWidth, dy: lineWidth)
                if hasTrack {
                    context.stroke(
                        Path(ellipseIn: circle), with: .style(.primary.opacity(0.2)), lineWidth: lineWidth)
                }
                let start = Angle.degrees(turn * 360 - 90)
                let arc = Path {
                    $0.addArc(
                        center: CGPoint(x: circle.midX, y: circle.midY), radius: min(circle.width, circle.height) / 2,
                        startAngle: start, endAngle: start + .degrees(0.28 * 360), clockwise: false)
                }
                context.stroke(
                    arc, with: .style(.primary), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
            // The line is drawn half outside the circle, which a canvas cuts off at its edge.
            .padding(-lineWidth)
        }
        .accessibilityHidden(true)
    }
}
