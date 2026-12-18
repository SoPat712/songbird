import DesignSystem
import SwiftUI

struct TransportButtonStyle: ButtonStyle {
    let pressedScale: CGFloat
    /// Apple Music's soft circle behind a held transport button.
    var showsPressCircle = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        configuration.label
            .scaleEffect(isPressed ? pressedScale : 1)
            .background {
                if showsPressCircle {
                    Circle()
                        .fill(.foreground.opacity(0.14))
                        .scaleEffect(isPressed || reduceMotion ? 1 : 0.7)
                        .opacity(isPressed ? 1 : 0)
                        .allowsHitTesting(false)
                }
            }
            .animation(
                isPressed
                    ? .easeOut(duration: 0.12)
                    : (reduceMotion ? SongbirdMotion.quickOut : SongbirdMotion.large),
                value: isPressed
            )
    }
}

struct TransportSkipButton: View {
    enum Direction {
        case previous, next

        var symbol: String { self == .next ? "forward.fill" : "backward.fill" }
        var label: String { self == .next ? String(localized: "Next") : String(localized: "Previous") }
    }

    let direction: Direction
    let size: CGFloat
    var width: CGFloat? = nil
    let height: CGFloat
    let action: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion: TransportConveyorMotion?
    @State private var motionTrigger = 0

    var body: some View {
        Button {
            if !reduceMotion {
                let now = Date.now
                let phase = motion?.phase(at: now) ?? 0
                let visiblePhase = phase - phase.rounded(.down)
                // Continue the visible phase and start a fresh cycle without queuing taps.
                motion = TransportConveyorMotion(
                    start: now, initialPhase: visiblePhase, targetPhase: visiblePhase > 0 ? 2 : 1)
                motionTrigger &+= 1
            }
            action()
        } label: {
            Image(systemName: direction.symbol)
                .font(.system(size: size))
                .hidden()
                .overlay {
                    if reduceMotion {
                        Image(systemName: direction.symbol)
                            .font(.system(size: size))
                    } else {
                        FrameTimeline(paused: motion == nil) { date in
                            TransportConveyorGlyph(phase: motion?.phase(at: date) ?? 0)
                                .scaleEffect(x: direction == .previous ? -1 : 1, y: 1)
                        }
                        .transaction { $0.animation = nil }
                    }
                }
                .frame(width: width)
                .frame(minWidth: 44, minHeight: height)
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .buttonStyle(TransportButtonStyle(pressedScale: 0.9))
        .accessibilityLabel(direction.label)
        .task(id: motionTrigger) {
            guard motion != nil else { return }
            do {
                try await Task.sleep(for: .milliseconds(360))
                try Task.checkCancellation()
                motion = nil
            } catch {
                // The next tap owns the remaining motion.
            }
        }
        .onChange(of: reduceMotion) {
            motion = nil
        }
    }
}

private struct TransportConveyorMotion {
    let start: Date
    let initialPhase: CGFloat
    let targetPhase: CGFloat

    func phase(at date: Date) -> CGFloat {
        let progress = min(max(date.timeIntervalSince(start) / 0.36, 0), 1)
        // Ease-out quint: a quick push that settles softly.
        let eased = 1 - pow(1 - progress, 5)
        return initialPhase + (targetPhase - initialPhase) * CGFloat(eased)
    }
}

/// Two triangles that step forward: a new one grows in at the back, the middle one slides
/// into the front slot, and the front one shrinks into its own tip, so nothing leaves the glyph.
private struct TransportConveyorGlyph: View {
    let phase: CGFloat

    var body: some View {
        GeometryReader { geometry in
            let gap = geometry.size.width * 0.04
            let triangleWidth = (geometry.size.width - gap) / 2
            let step = triangleWidth + gap
            let visiblePhase = phase - phase.rounded(.down)
            ZStack(alignment: .leading) {
                triangle(width: triangleWidth, height: geometry.size.height)
                    .scaleEffect(visiblePhase, anchor: .leading)
                    .opacity(Double(visiblePhase))
                triangle(width: triangleWidth, height: geometry.size.height)
                    .offset(x: visiblePhase * step)
                triangle(width: triangleWidth, height: geometry.size.height)
                    .scaleEffect(1 - visiblePhase, anchor: .trailing)
                    .opacity(Double(1 - visiblePhase))
                    .offset(x: step)
            }
        }
        .allowsHitTesting(false)
    }

    private func triangle(width: CGFloat, height: CGFloat) -> some View {
        TransportTriangle()
            .fill(.foreground)
            .frame(width: width, height: height)
    }
}

private struct TransportTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.1))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + rect.width * 0.12, y: rect.minY + rect.height * 0.04),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.06, y: rect.midY - rect.height * 0.07))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - rect.width * 0.06, y: rect.midY + rect.height * 0.07),
            control: CGPoint(x: rect.maxX + rect.width * 0.08, y: rect.midY)
        )
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.12, y: rect.maxY - rect.height * 0.04))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - rect.height * 0.1),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.closeSubpath()
        return path
    }
}
