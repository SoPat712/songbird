import DesignSystem
import LyricsKit
import Observation
import PlaybackEngine
import Player
import SwiftUI

/// The first visual text line, or the opening interlude, in the lyric scroll view.
struct LyricsFirstRowAnchor {
    let bounds: Anchor<CGRect>
    var interlude: LyricInterlude?
}

struct LyricsFirstRowPreference: PreferenceKey {
    static var defaultValue: LyricsFirstRowAnchor? { nil }

    static func reduce(value: inout LyricsFirstRowAnchor?, nextValue: () -> LyricsFirstRowAnchor?) {
        value = value ?? nextValue()
    }
}

struct LyricsFirstRowFrame: Equatable {
    let bounds: CGRect
    var interlude: LyricInterlude?
}

/// Keeps the opening interlude on the loading cue's breathing clock.
struct LyricsLoadingHandoff: Equatable {
    let startedAt: Date
    let handedOffAt: Date
    let position: TimeInterval
    let motion: LyricsLoadingDotMotion
}

/// Both sides of the cross-fade advance the same main-actor spring state.
@MainActor
@Observable
final class LyricsLoadingDotMotion: Equatable {
    var state = LyricsMotionState()

    nonisolated static func == (lhs: LyricsLoadingDotMotion, rhs: LyricsLoadingDotMotion) -> Bool {
        lhs === rhs
    }
}

/// Separates the first row's dissolve from the ordinary entrance of subsequent rows.
struct LyricsLoadingReveal: Equatable {
    var firstRowProgress: CGFloat = 0
    var followingRowsAreShown = false
    var handoff: LyricsLoadingHandoff?
    var isComplete = false
}

/// Measures rendered glyphs even while the entrance mask hides them.
struct LyricsLoadingTextRenderer<Renderer: TextRenderer>: TextRenderer {
    var renderer: Renderer
    var progress: CGFloat
    var onFirstLineBounds: (@MainActor @Sendable (CGRect) -> Void)?

    var animatableData: AnimatablePair<Renderer.AnimatableData, CGFloat> {
        get { AnimatablePair(renderer.animatableData, progress) }
        set {
            renderer.animatableData = newValue.first
            progress = newValue.second
        }
    }

    var displayPadding: EdgeInsets { renderer.displayPadding }

    func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize {
        renderer.sizeThatFits(proposal: proposal, text: text)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if let first = layout.first, let onFirstLineBounds {
            let bounds = first.typographicBounds.rect
            // Rendering can run off the main thread; publish only the value after drawing.
            Task { @MainActor in onFirstLineBounds(bounds) }
        }
        guard progress > 0 else { return }
        guard progress < 1 else {
            renderer.draw(layout: layout, in: &context)
            return
        }
        let bounds = layout.reduce(CGRect.null) { $0.union($1.typographicBounds.rect) }
        guard !bounds.isNull else { return }
        let feather = bounds.width * 0.3
        let sweep = bounds.minX - feather + (bounds.width + feather) * progress
        var masked = context
        masked.clipToLayer { mask in
            mask.fill(
                Path(bounds.insetBy(dx: -32, dy: -36)),
                with: .linearGradient(
                    Gradient(colors: [.white, .clear]),
                    startPoint: CGPoint(x: sweep, y: bounds.midY),
                    endPoint: CGPoint(x: sweep + feather, y: bounds.midY)
                ))
        }
        renderer.draw(layout: layout, in: &masked)
    }
}

/// Shares the interlude's dot geometry and visual targets through the loading handoff.
struct LyricsLoadingDots: View {
    let startedAt: Date
    let playbackClock: LyricsClock
    let motion: LyricsLoadingDotMotion
    var frozenAt: Date?
    var handoff: LyricsLoadingHandoff?
    var interlude: LyricInterlude?
    var merge: CGFloat = 0
    var stageIsVisible = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .largeTitle) private var dotSize: CGFloat = 9
    @ScaledMetric(relativeTo: .largeTitle) private var lineHeight: CGFloat = 39

    var body: some View {
        FrameTimeline(
            paused: (reduceMotion && handoff == nil) || frozenAt != nil || !stageIsVisible
                || scenePhase != .active || (handoff != nil && playbackClock.anchor.rate == 0 && motion.state.isSettled)
        ) { frameDate in
            let date = frozenAt ?? frameDate
            let position = playbackClock.position(at: LyricsFrameTime.hostTime)
            let elapsed = max(
                0,
                handoff.map {
                    $0.handedOffAt.timeIntervalSince(startedAt) + position - $0.position
                } ?? date.timeIntervalSince(startedAt))
            let breath = 1 + 0.12 * sin(elapsed * 2 * .pi / 1.5)
            let blend = handoff.map { min(1, max(0, date.timeIntervalSince($0.handedOffAt) / 0.25)) } ?? 0
            let contrast = LyricsContrastStyle(isIncreased: colorSchemeContrast == .increased)
            let targets = (0..<3).map { index in
                let phase = max(0, elapsed - Double(index) * 0.2) * 2 * .pi / 1.5
                let loadingProgress = (1 - cos(phase)) / 2
                let interludeProgress =
                    interlude.map { gap in
                        let duration = (gap.end - gap.start) / 3
                        let start = gap.start + Double(index) * duration
                        return LyricsMotion.wordProgress(
                            start: start, end: start + duration, at: position, reduceMotion: reduceMotion)
                    } ?? loadingProgress
                let progress = loadingProgress + (interludeProgress - loadingProgress) * blend
                return LyricsMotionTargets.dot(progress: progress, breathingScale: breath)
            }
            let values = reduceMotion ? targets : motion.state.values
            HStack(spacing: dotSize * 0.9) {
                ForEach(0..<3) { index in
                    let value = values.indices.contains(index) ? values[index] : .unsung
                    let glow = reduceMotion || contrast.isIncreased ? 0 : value.glow
                    Circle()
                        .fill(.white)
                        .frame(width: dotSize, height: dotSize)
                        .opacity(
                            contrast.lineOpacity(reduceMotion && handoff == nil ? 0.7 : 0.3 + 0.7 * value.progress)
                        )
                        .shadow(color: .white.opacity(0.35 * glow), radius: 4 + 2 * glow)
                        .scaleEffect(reduceMotion ? 1 : value.scale)
                        .offset(
                            x: (dotSize * 1.4 - (dotSize / 2 + CGFloat(index) * dotSize * 1.9)) * merge,
                            y: reduceMotion ? 0 : value.height * lineHeight * (1 - merge)
                        )
                }
            }
            .onChange(of: frameDate, initial: true) {
                guard frozenAt == nil, stageIsVisible, scenePhase == .active, !reduceMotion else { return }
                withTransaction(Transaction(animation: nil)) {
                    motion.state.advance(toward: targets, at: PlaybackTimingAnchor.currentHostTime)
                }
            }
        }
        .accessibilityHidden(true)
        .onChange(of: stageIsVisible) { motion.state.pause() }
        .onChange(of: scenePhase) { motion.state.pause() }
    }
}

/// Draws the loading cue and its pill in the lyric scroll view's coordinate space.
struct LyricsLoadingIndicator: View {
    let startedAt: Date
    let position: TimeInterval
    let motion: LyricsLoadingDotMotion
    var firstRow: LyricsFirstRowFrame?
    var frozenAt: Date?
    var handoff: LyricsLoadingHandoff?
    var merge: CGFloat = 0
    var stretch: CGFloat = 0
    var dissolve: CGFloat = 0
    var cueScale: CGFloat = 1
    var isLoading = true
    var stageIsVisible = true

    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.isPadDevice) private var isPadDevice
    @ScaledMetric(relativeTo: .largeTitle) private var dotSize: CGFloat = 9
    @ScaledMetric(relativeTo: .largeTitle) private var lineHeight: CGFloat = 39
    @ScaledMetric(relativeTo: .largeTitle) private var tabletLineHeight: CGFloat = 50
    @State private var fallbackTimelineID = UUID()

    var body: some View {
        GeometryReader { geometry in
            let isTabletLayout = usesTabletLayout && !dynamicTypeSize.isAccessibilitySize
            let leading: CGFloat = isTabletLayout ? 0 : 24
            let height = isTabletLayout ? tabletLineHeight : lineHeight
            // Phones start timed lyrics 12 pt from the top, so the cue waits where the first line will appear;
            // elsewhere its center sits 0.17 row heights below the 0.33 scroll anchor.
            let centerY =
                dynamicTypeSize.isAccessibilitySize
                ? 56 + height / 2
                : !isPadDevice && !isTabletLayout
                    ? 12 + height / 2
                    : geometry.size.height * 0.33 + height * 0.17
            let shortWidth = dotSize * 2.8
            let target =
                firstRow?.bounds ?? CGRect(x: leading, y: centerY - height / 2, width: shortWidth, height: height)
            ZStack(alignment: .topLeading) {
                LyricsLoadingDots(
                    startedAt: startedAt,
                    playbackClock: player?.lyricsClock
                        ?? LyricsClock(
                            anchor: PlaybackTimingAnchor(position: position, timelineID: fallbackTimelineID),
                            perceptualLead: 0
                        ), motion: motion,
                    frozenAt: frozenAt, handoff: handoff, interlude: firstRow?.interlude, merge: merge,
                    stageIsVisible: stageIsVisible && merge < 0.999
                )
                .opacity(1 - Double(merge))
                .scaleEffect(cueScale, anchor: .leading)
                .position(x: leading + dotSize * 2.4, y: centerY)

                Capsule()
                    .fill(.white)
                    .frame(
                        width: shortWidth + (target.width - shortWidth) * stretch,
                        height: dotSize + (max(1, target.height - 6) - dotSize) * stretch
                    )
                    .shadow(color: .white.opacity(0.35), radius: 6)
                    .blur(radius: dissolve * 8)
                    .opacity(Double(merge * (1 - dissolve)))
                    .position(
                        x: leading + shortWidth / 2 + (target.midX - leading - shortWidth / 2) * stretch,
                        y: centerY + (target.midY - centerY) * stretch
                    )
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading lyrics")
        .accessibilityHidden(!isLoading)
    }
}
