import Foundation
import LyricsKit
import Observation
import SwiftUI

/// Selection inputs observed by each row's drawing parts independently.
@MainActor
@Observable
final class LyricsStageRowState {
    let index: Int?
    private let groupID: Int?
    private let isBackground: Bool
    private let start: TimeInterval?
    private(set) var isCurrent = false
    private(set) var isActive = false
    private(set) var isEmphasized = false

    init(index: Int? = nil, groupID: Int? = nil, isBackground: Bool = false, start: TimeInterval? = nil) {
        self.index = index
        self.groupID = groupID
        self.isBackground = isBackground
        self.start = start
    }

    func update(current: Int?, currentGroupID: Int?, intro: Int?, position: TimeInterval, timeline: LyricsTimeline) {
        guard let index else { return }
        let currentRow = index == current
        let active =
            currentRow || (current != nil && timeline.isSungAlong(lineIndex: index, at: position))
            || LyricsStageModel.backgroundIsLit(
                isBackground: isBackground, hasCurrentLine: current != nil,
                timelineIsActive: timeline.isLineActive(lineIndex: index, at: position),
                start: start, position: position, sharesCurrentGroup: groupID == currentGroupID
            )
        let emphasized = active || index == intro
        if isCurrent != currentRow { isCurrent = currentRow }
        if isActive != active { isActive = active }
        if isEmphasized != emphasized { isEmphasized = emphasized }
    }
}

/// Browsing and direction changes invalidate controls; spoken-line bookkeeping stays unobserved.
@MainActor
@Observable
final class LyricsStageFollowingState {
    @ObservationIgnored private var value = LyricsFollowingState()
    private(set) var isBrowsing = false
    /// Which way the arrow points: up when the line being sung has gone past its place, down when it is still below.
    private(set) var currentLineIsAbove = false

    var snapshot: LyricsFollowingState { value }

    func restore(_ snapshot: LyricsFollowingState) {
        value = snapshot
        if isBrowsing != value.isBrowsing { isBrowsing = value.isBrowsing }
    }

    func beginBrowsing() {
        value.beginBrowsing()
        if !isBrowsing { isBrowsing = true }
    }

    @discardableResult
    func resumeAutomatically(accessibilityInteractionIsActive: Bool) -> Bool {
        let resumed = value.resumeAutomatically(accessibilityInteractionIsActive: accessibilityInteractionIsActive)
        if isBrowsing != value.isBrowsing { isBrowsing = value.isBrowsing }
        return resumed
    }

    func followPlayback() {
        value.followPlayback()
        if isBrowsing { isBrowsing = false }
    }

    func pointArrow(up isAbove: Bool) {
        if currentLineIsAbove != isAbove { currentLineIsAbove = isAbove }
    }

    func resetAnnouncements() { value.resetAnnouncements() }

    func shouldAnnounce(_ index: Int?, voiceOverIsRunning: Bool, isVisible: Bool) -> Bool {
        value.shouldAnnounce(index, voiceOverIsRunning: voiceOverIsRunning, isVisible: isVisible)
    }
}

/// Owns measured row geometry and motion independently of the view hierarchy.
@MainActor
final class LyricsStageModel {
    struct Row: Sendable {
        let spacingAfter: CGFloat
    }

    struct Appearance: Sendable {
        var blur: CGFloat = 0
        var opacity: Double = 1
        var scale: CGFloat = 1
    }

    enum Motion: Sendable {
        case immediate
        case wave(currentRow: Int, firstVisibleRow: Int, response: TimeInterval)
        case jump
        case follow
    }

    /// LyricsSpring supplies the position response. The homogeneous velocity response lets a
    /// momentum handoff retain velocity without requiring a velocity setter on LyricsSpring.
    private struct Spring {
        private var position: LyricsSpring
        private var initialVelocity = 0.0
        private var velocityElapsed: TimeInterval = 0
        private var velocityOffset = 0.0
        private var offsetVelocity = 0.0
        private(set) var target: Double
        private(set) var feel: LyricsSpring.Feel

        init(_ value: Double, feel: LyricsSpring.Feel) {
            position = LyricsSpring(value: value)
            target = value
            self.feel = feel
        }

        var value: Double { position.value + velocityOffset }
        var velocity: Double { position.velocity + offsetVelocity }
        var isSettled: Bool { abs(value - target) < 0.0001 && abs(velocity) < 0.001 }

        @discardableResult
        mutating func retarget(_ target: Double, feel: LyricsSpring.Feel) -> Bool {
            guard target.isFinite else { return false }
            guard
                self.target != target || self.feel.response != feel.response
                    || self.feel.dampingRatio != feel.dampingRatio
            else { return false }
            let value = self.value
            let velocity = self.velocity
            self.target = target
            self.feel = feel
            rebase(to: value, velocity: velocity)
            return true
        }

        mutating func reset(to value: Double, velocity: Double = 0) {
            target = value
            rebase(to: value, velocity: velocity)
        }

        mutating func translate(by distance: Double, addingVelocity velocity: Double = 0) {
            guard distance.isFinite, velocity.isFinite else { return }
            let value = self.value + distance
            let combinedVelocity = self.velocity + velocity
            target += distance
            rebase(to: value, velocity: combinedVelocity)
        }

        mutating func advance(_ elapsed: TimeInterval) {
            guard elapsed.isFinite, elapsed > 0, !isSettled else { return }
            position.advance(toward: target, elapsed: elapsed, feel: feel)
            if initialVelocity != 0 {
                velocityElapsed += elapsed
                let frequency = 2 * Double.pi / feel.response
                let damping = feel.dampingRatio
                if damping < 1 {
                    let decay = damping * frequency
                    let oscillation = frequency * sqrt(1 - damping * damping)
                    let phase = oscillation * velocityElapsed
                    let envelope = exp(-decay * velocityElapsed)
                    velocityOffset = initialVelocity * envelope * sin(phase) / oscillation
                    offsetVelocity =
                        initialVelocity * envelope
                        * (cos(phase) - decay * sin(phase) / oscillation)
                } else if damping == 1 {
                    let envelope = exp(-frequency * velocityElapsed)
                    velocityOffset = initialVelocity * velocityElapsed * envelope
                    offsetVelocity = initialVelocity * envelope * (1 - frequency * velocityElapsed)
                } else {
                    let root = sqrt(damping * damping - 1)
                    let slow = -frequency / (damping + root)
                    let fast = -frequency * (damping + root)
                    let coefficient = initialVelocity / (slow - fast)
                    let slowWave = exp(slow * velocityElapsed)
                    let fastWave = exp(fast * velocityElapsed)
                    velocityOffset = coefficient * (slowWave - fastWave)
                    offsetVelocity = coefficient * (slow * slowWave - fast * fastWave)
                }
            }
            if isSettled { reset(to: target) }
        }

        private mutating func rebase(to value: Double, velocity: Double) {
            position.reset(to: value)
            initialVelocity = velocity
            velocityElapsed = 0
            velocityOffset = 0
            offsetVelocity = velocity
        }
    }

    private struct OpacityTransition {
        private(set) var value = 1.0
        private var origin = 1.0
        private var target = 1.0
        private var startTime: TimeInterval = 0
        private var duration: TimeInterval = 0

        var isSettled: Bool { duration == 0 }

        mutating func retarget(_ target: Double, duration: TimeInterval, at time: TimeInterval) {
            guard self.target != target else { return }
            guard value != target else {
                reset(to: target)
                return
            }
            origin = value
            self.target = target
            startTime = time
            self.duration = duration
        }

        mutating func reset(to value: Double) {
            self.value = value
            origin = value
            target = value
            startTime = 0
            duration = 0
        }

        mutating func advance(to time: TimeInterval) {
            guard !isSettled else { return }
            guard time < startTime + duration else {
                reset(to: target)
                return
            }
            let progress = max(0, (time - startTime) / duration)
            value = origin + (target - origin) * UnitCurve.easeInOut.value(at: progress)
        }
    }

    private struct RowState {
        var spacingAfter: CGFloat
        var height: CGFloat = 0
        var top: CGFloat = 0
        var y = Spring(0, feel: LyricsStageModel.followFeel)
        /// How far the row is still drawn from `y` after a re-layout while browsing; it eases to zero. `y` itself
        /// holds still while browsing, so the easing can't live there.
        var shift = Spring(0, feel: LyricsStageModel.followFeel)
        var yStartTime: TimeInterval = 0
        var pendingY: Double?
        var pendingFeel = LyricsStageModel.followFeel
        var blur = Spring(0, feel: LyricsStageModel.lineFeel)
        var opacity = OpacityTransition()
        var scale = Spring(1, feel: LyricsStageModel.lineFeel)
    }

    private enum Interaction {
        case idle
        case dragging
        case momentum
        case returning
    }

    nonisolated private static let followFeel = LyricsSpring.Feel(response: 0.45, dampingRatio: 1)
    nonisolated private static let jumpFeel = LyricsSpring.Feel(response: 0.63, dampingRatio: 0.83)
    nonisolated private static let lineFeel: LyricsSpring.Feel = {
        let spring = SwiftUI.Spring.smooth(duration: LyricsLineTransition.duration)
        return LyricsSpring.Feel(response: spring.response, dampingRatio: spring.dampingRatio)
    }()
    nonisolated private static let momentumDecay = -1_000 * log(0.998)
    nonisolated private static let stoppingVelocity = 1.0

    private var rows: [RowState] = []
    private var viewportSize = CGSize.zero
    private var leadingPadding: CGFloat = 0
    private var columnWidth: CGFloat = 0
    private var topPadding: CGFloat = 0
    private var bottomPadding: CGFloat = 0
    private var readingFraction: CGFloat = 0.3
    /// The part of the viewport above the controls, or above what a smaller pane hides.
    private var visibleHeight: CGFloat = 0
    /// The fade at the visible part's lower end, which a line being sung stays above.
    private var fadeHeight: CGFloat = 0
    /// What lies over the visible part's upper end, which a line being sung stays below where it has the room.
    private var coveredHeight: CGFloat = 0
    private var accessibilityTopInset: CGFloat?
    private var layoutIsDirty = true
    private var followedRows: (first: Int, last: Int)?
    private var followOffsetAdjustment: CGFloat = 0
    private var referenceRow = 0
    private var isBrowsing = false
    private var lastFrameTime: TimeInterval?
    private var interaction = Interaction.idle
    private var panTranslation = 0.0
    private var panOriginOffset = 0.0
    private var rawPanOriginOffset = 0.0
    private var currentRawOffset = 0.0
    private var lastDragTranslation = 0.0
    private var lastDragTime: TimeInterval?
    private var dragVelocity = 0.0
    private var momentumStartTime: TimeInterval = 0
    private var momentumOriginOffset = 0.0
    private var momentumInitialVelocity = 0.0
    private var momentumStopElapsed: TimeInterval = 0
    private var returnStartTime: TimeInterval = 0
    private var returnSpring = Spring(0, feel: LyricsStageModel.followFeel)

    private(set) var contentHeight: CGFloat = 0
    private(set) var scrollingIdleSince: TimeInterval?

    var rowCount: Int { rows.count }

    var scrollOffset: CGFloat {
        guard rows.indices.contains(referenceRow) else { return 0 }
        return rows[referenceRow].top - CGFloat(rows[referenceRow].y.value + panTranslation)
    }

    /// How far these rows have gone up past the place where the lyrics would hold them; below zero while they are
    /// still under it.
    func distancePastRest(firstRow: Int, lastRow: Int) -> CGFloat {
        guard rows.indices.contains(firstRow), rows.indices.contains(lastRow) else { return 0 }
        return scrollOffset - followOffset(first: firstRow, last: lastRow, adjustment: 0)
    }

    /// How far past the edge the rows' middle still counts as beside them: about one line. On its side a phone shows
    /// two or three lines, and lyrics stopped a single line off never followed the song again.
    private static let nearReach: CGFloat = 64

    /// Whether these rows are on screen, or just past its edge.
    func isNear(firstRow: Int, lastRow: Int) -> Bool {
        guard rows.indices.contains(firstRow), rows.indices.contains(lastRow) else { return false }
        let middle = (frame(at: firstRow).minY + frame(at: lastRow).maxY) / 2
        return middle > coveredHeight - Self.nearReach && middle < visibleHeight + Self.nearReach
    }

    var isDecelerating: Bool {
        switch interaction {
        case .momentum, .returning: true
        case .idle, .dragging: false
        }
    }

    var isMoving: Bool {
        if interaction != .idle { return true }
        for index in rows.indices {
            if (!isBrowsing && (rows[index].pendingY != nil || !rows[index].y.isSettled)) || !rows[index].blur.isSettled
                || !rows[index].opacity.isSettled || !rows[index].scale.isSettled || !rows[index].shift.isSettled
            {
                return true
            }
        }
        return false
    }

    func configure(rows: [Row]) {
        self.rows.removeAll(keepingCapacity: true)
        self.rows.reserveCapacity(rows.count)
        for row in rows {
            self.rows.append(RowState(spacingAfter: finiteNonnegative(row.spacingAfter)))
        }
        followedRows = nil
        followOffsetAdjustment = 0
        referenceRow = 0
        isBrowsing = false
        lastFrameTime = nil
        interaction = .idle
        panTranslation = 0
        panOriginOffset = 0
        rawPanOriginOffset = 0
        currentRawOffset = 0
        lastDragTranslation = 0
        lastDragTime = nil
        dragVelocity = 0
        contentHeight = 0
        scrollingIdleSince = nil
        layoutIsDirty = true
    }

    @discardableResult
    func setHeight(_ height: CGFloat, at index: Int) -> Bool {
        guard rows.indices.contains(index), height.isFinite, height >= 0,
            rows[index].height != height
        else { return false }
        rows[index].height = height
        layoutIsDirty = true
        return true
    }

    func setSpacing(_ spacing: CGFloat, after index: Int) {
        guard rows.indices.contains(index), spacing.isFinite else { return }
        let spacing = max(0, spacing)
        guard rows[index].spacingAfter != spacing else { return }
        rows[index].spacingAfter = spacing
        layoutIsDirty = true
    }

    func setViewport(
        size: CGSize, leadingPadding: CGFloat, columnWidth: CGFloat,
        topPadding: CGFloat, bottomPadding: CGFloat, readingFraction: CGFloat,
        visibleHeight: CGFloat? = nil, fadeHeight: CGFloat = 0, coveredHeight: CGFloat = 0,
        accessibilityTopInset: CGFloat?, at time: TimeInterval
    ) {
        let size = CGSize(width: finiteNonnegative(size.width), height: finiteNonnegative(size.height))
        let leading = leadingPadding.isFinite ? leadingPadding : 0
        let width = finiteNonnegative(columnWidth)
        let top = finiteNonnegative(topPadding)
        let bottom = finiteNonnegative(bottomPadding)
        let fraction = readingFraction.isFinite ? min(1, max(0, readingFraction)) : 0.3
        let visible = min(size.height, finiteNonnegative(visibleHeight ?? size.height))
        let fade = finiteNonnegative(fadeHeight)
        let covered = finiteNonnegative(coveredHeight)
        let inset = accessibilityTopInset.flatMap { $0.isFinite ? max(0, $0) : nil }
        guard
            viewportSize != size || self.leadingPadding != leading || self.columnWidth != width
                || self.topPadding != top || self.bottomPadding != bottom || self.readingFraction != fraction
                || self.visibleHeight != visible || self.fadeHeight != fade || self.coveredHeight != covered
                || self.accessibilityTopInset != inset
        else { return }
        advance(to: time)
        viewportSize = size
        self.leadingPadding = leading
        self.columnWidth = width
        self.topPadding = top
        self.bottomPadding = bottom
        self.readingFraction = fraction
        self.visibleHeight = visible
        self.fadeHeight = fade
        self.coveredHeight = covered
        self.accessibilityTopInset = inset
        layoutIsDirty = true
    }

    func finishMeasurements(at time: TimeInterval, animated: Bool) {
        guard time.isFinite else { return }
        advance(to: time)
        guard layoutIsDirty else { return }
        let offset = scrollOffset
        // While browsing, the line at the top of the screen keeps its place. The line being sung may be a hundred
        // lines away, and holding that one still moved everything on screen by all the heights in between
        // (translating while scrolled away snapped the lyrics up and down).
        let anchorRow = isBrowsing ? rows.indices.first { frame(at: $0).maxY > 0 } ?? referenceRow : referenceRow
        let oldAnchorTop = rows.indices.contains(anchorRow) ? rows[anchorRow].top : 0
        var top = topPadding
        for index in rows.indices {
            let previousTop = rows[index].top
            rows[index].top = top
            if isBrowsing {
                let moved = Double(top - previousTop)
                rows[index].y.translate(by: moved)
                if animated { rows[index].shift.translate(by: -moved) }
            }
            top += rows[index].height
            if index + 1 < rows.count { top += rows[index].spacingAfter }
        }
        contentHeight = top + bottomPadding
        layoutIsDirty = false
        if isBrowsing {
            let anchorShift = rows.indices.contains(anchorRow) ? Double(rows[anchorRow].top - oldAnchorTop) : 0
            for index in rows.indices {
                rows[index].y.translate(by: -anchorShift)
                guard animated else { continue }
                // Each line is still drawn where it was, and eases to its new place.
                rows[index].shift.translate(by: anchorShift)
                rows[index].shift.retarget(0, feel: Self.followFeel)
            }
            panOriginOffset += anchorShift
            currentRawOffset += anchorShift
            switch interaction {
            case .dragging:
                rawPanOriginOffset = rawOffset(forDisplayed: Double(scrollOffset)) + lastDragTranslation
                currentRawOffset = rawPanOriginOffset - lastDragTranslation
            case .momentum:
                let velocity = Self.momentum(
                    velocity: momentumInitialVelocity, elapsed: max(0, time - momentumStartTime)
                ).velocity
                startMomentum(velocity: velocity, at: time)
            case .returning:
                returnSpring.retarget(
                    panOriginOffset - Double(clampedOffset(scrollOffset)), feel: Self.followFeel
                )
            case .idle:
                break
            }
        } else if let followedRows {
            let offset = followOffset(first: followedRows.first, last: followedRows.last)
            // Measurement must not restart a wave or snap a row whose spring is already moving.
            for index in rows.indices {
                let target = Double(rows[index].top - offset)
                if !animated, rows[index].pendingY != nil {
                    rows[index].pendingY = target
                } else if animated || !rows[index].y.isSettled {
                    let feel = animated ? Self.followFeel : rows[index].y.feel
                    rows[index].pendingY = nil
                    rows[index].y.retarget(target, feel: feel)
                } else {
                    rows[index].y.reset(to: target)
                }
            }
        } else {
            applyOffset(clampedOffset(offset), at: time, motion: animated ? .follow : .immediate)
        }
    }

    func follow(firstRow: Int, lastRow: Int, at time: TimeInterval, motion: Motion) {
        guard time.isFinite, rows.indices.contains(firstRow) else { return }
        advance(to: time)
        // A follow stops a coasting throw where it is and springs back from rest. Handed the throw's speed, the lines
        // kept sliding away for a moment after Back to current line was tapped before they turned back.
        absorbPan()
        interaction = .idle
        isBrowsing = false
        let last = max(firstRow, min(rows.count - 1, lastRow))
        followedRows = (firstRow, last)
        followOffsetAdjustment = 0
        referenceRow = firstRow
        applyFollow(first: firstRow, last: last, at: time, motion: motion)
    }

    func setAppearance(
        _ appearance: Appearance, for index: Int, at time: TimeInterval,
        style: LyricsStyle = .current, isActive: Bool = false, reduceMotion: Bool = false, immediate: Bool = false
    ) {
        guard time.isFinite, rows.indices.contains(index) else { return }
        advance(to: time)
        let blur = isActive ? 0 : Double(finiteNonnegative(appearance.blur))
        let opacity = appearance.opacity.isFinite ? min(1, max(0, appearance.opacity)) : 1
        let scale = Double(finiteNonnegative(appearance.scale))
        if immediate || reduceMotion {
            rows[index].blur.reset(to: blur)
            rows[index].opacity.reset(to: opacity)
            rows[index].scale.reset(to: scale)
        } else {
            // The line becoming current eases to sharp like every other change of blur. Made sharp in one frame it
            // popped ahead of its own rise and fade.
            // The renderer shows its sweep through the fading blur from the start.
            rows[index].blur.retarget(blur, feel: Self.lineFeel)
            let duration = style == .soft ? (isActive ? LyricsStyle.softFadeIn : LyricsStyle.softFadeOut) : 0.25
            rows[index].opacity.retarget(opacity, duration: duration, at: lastFrameTime ?? time)
            rows[index].scale.retarget(scale, feel: Self.lineFeel)
        }
    }

    func advance(to time: TimeInterval) {
        guard time.isFinite else { return }
        let previousTime = lastFrameTime ?? time
        let time = max(previousTime, time)
        let elapsed = time - previousTime
        lastFrameTime = time
        guard elapsed > 0 else { return }
        let wasDecelerating = isDecelerating
        for index in rows.indices {
            if !isBrowsing {
                if let target = rows[index].pendingY, time >= rows[index].yStartTime {
                    let start = rows[index].yStartTime
                    let feel = rows[index].pendingFeel
                    rows[index].y.advance(max(0, start - previousTime))
                    rows[index].y.retarget(target, feel: feel)
                    rows[index].pendingY = nil
                    rows[index].y.advance(time - max(previousTime, start))
                } else {
                    // A rapid new wave must not freeze a row during its next stagger delay.
                    rows[index].y.advance(elapsed)
                }
            }
            rows[index].shift.advance(elapsed)
            rows[index].blur.advance(elapsed)
            rows[index].opacity.advance(to: time)
            rows[index].scale.advance(elapsed)
        }
        if interaction == .momentum { advanceMomentum(to: time) }
        if interaction == .returning {
            returnSpring.advance(max(0, time - max(previousTime, returnStartTime)))
            panTranslation = returnSpring.value
            if returnSpring.isSettled {
                absorbPan()
                interaction = .idle
            }
        }
        if wasDecelerating, !isDecelerating { scrollingIdleSince = time }
    }

    func frame(at index: Int) -> CGRect {
        guard rows.indices.contains(index) else { return .zero }
        return CGRect(
            x: leadingPadding, y: CGFloat(rows[index].y.value + panTranslation + rows[index].shift.value),
            width: columnWidth, height: rows[index].height
        )
    }

    func appearance(at index: Int) -> Appearance {
        guard rows.indices.contains(index) else { return Appearance() }
        return Appearance(
            blur: CGFloat(max(0, rows[index].blur.value)),
            opacity: min(1, max(0, rows[index].opacity.value)),
            scale: CGFloat(max(0, rows[index].scale.value))
        )
    }

    func targetY(for index: Int) -> CGFloat {
        guard rows.indices.contains(index) else { return 0 }
        let translation = interaction == .returning ? returnSpring.target : panTranslation
        return CGFloat((rows[index].pendingY ?? rows[index].y.target) + translation)
    }

    /// How far above or below a line a tap still means that line. The space between two lines belongs to the nearer
    /// one: it was nobody's, and a tap there shows or hides the controls, so tapping the space above the line being
    /// sung to go up flipped the controls instead.
    /// Further from every line than this is empty space as before.
    static let gapReach: CGFloat = 32

    func hitTest(_ point: CGPoint) -> Int? {
        guard point.x.isFinite, point.y.isFinite, columnWidth > 0,
            point.x >= leadingPadding, point.x <= leadingPadding + columnWidth
        else { return nil }
        var actualRow: Int?
        var nearbyRow: Int?
        var actualDistance = CGFloat.infinity
        var nearbyDistance = CGFloat.infinity
        for index in rows.indices where rows[index].height > 0 {
            let frame = frame(at: index)
            let distance = abs(point.y - frame.midY)
            if point.y >= frame.minY, point.y <= frame.maxY, distance < actualDistance {
                actualRow = index
                actualDistance = distance
            }
            let outside = max(frame.minY - point.y, point.y - frame.maxY, 0)
            if outside <= Self.gapReach, outside < nearbyDistance {
                nearbyRow = index
                nearbyDistance = outside
            }
        }
        return actualRow ?? nearbyRow
    }

    func beginPan(at time: TimeInterval) {
        guard time.isFinite else { return }
        advance(to: time)
        absorbPan()
        for index in rows.indices {
            rows[index].pendingY = nil
            rows[index].y.reset(to: rows[index].y.value)
        }
        isBrowsing = true
        interaction = .dragging
        scrollingIdleSince = nil
        panOriginOffset = Double(scrollOffset)
        rawPanOriginOffset = rawOffset(forDisplayed: panOriginOffset)
        currentRawOffset = rawPanOriginOffset
        lastDragTranslation = 0
        lastDragTime = time
        dragVelocity = 0
    }

    func pan(translation: CGFloat, at time: TimeInterval) {
        guard time.isFinite, translation.isFinite else { return }
        if interaction != .dragging { beginPan(at: time) }
        advance(to: time)
        let previousTranslation = panTranslation
        lastDragTranslation = Double(translation)
        currentRawOffset = rawPanOriginOffset - lastDragTranslation
        panTranslation = panOriginOffset - displayedOffset(forRaw: currentRawOffset)
        if let lastDragTime, time > lastDragTime {
            dragVelocity = (panTranslation - previousTranslation) / (time - lastDragTime)
        }
        lastDragTime = max(lastDragTime ?? time, time)
    }

    /// Whether the lyrics are still coasting from a throw.
    var isCoasting: Bool { interaction == .momentum }

    /// A finger landing on coasting lyrics catches them where they are, as a system scroll view does.
    func catchMomentum(at time: TimeInterval) {
        guard interaction == .momentum else { return }
        beginPan(at: time)
        endPan(velocity: 0, at: time)
    }

    func endPan(velocity: CGFloat, at time: TimeInterval) {
        guard time.isFinite, interaction == .dragging else { return }
        advance(to: time)
        let velocity = velocity.isFinite ? Double(velocity) : 0
        startMomentum(velocity: velocity, at: time)
        if interaction == .idle { scrollingIdleSince = time }
    }

    func stop(at time: TimeInterval) {
        guard time.isFinite else { return }
        advance(to: time)
        absorbPan()
        interaction = .idle
        for index in rows.indices {
            rows[index].pendingY = nil
            rows[index].y.reset(to: rows[index].y.value)
            rows[index].blur.reset(to: rows[index].blur.value)
            rows[index].opacity.reset(to: rows[index].opacity.value)
            rows[index].scale.reset(to: rows[index].scale.value)
        }
    }

    func restoreScrollOffset(_ offset: CGFloat, at time: TimeInterval) {
        guard offset.isFinite, time.isFinite else { return }
        advance(to: time)
        absorbPan()
        interaction = .idle
        isBrowsing = true
        scrollingIdleSince = time
        applyOffset(clampedOffset(offset), at: time, motion: .immediate)
    }

    /// Keeps a translated line at its captured screen position until the next following action.
    func preserveAnchor(row index: Int, screenY: CGFloat, at time: TimeInterval, animated: Bool) {
        guard time.isFinite, screenY.isFinite, !isBrowsing, rows.indices.contains(index),
            let followedRows
        else { return }
        advance(to: time)
        let desiredOffset = clampedOffset(rows[index].top - screenY)
        followOffsetAdjustment += desiredOffset - followOffset(first: followedRows.first, last: followedRows.last)
        applyOffset(desiredOffset, at: time, motion: animated ? .follow : .immediate)
    }

    /// The continuous integral of UIKit's 0.998 decay per millisecond.
    nonisolated static func momentum(velocity: Double, elapsed: TimeInterval) -> (distance: Double, velocity: Double) {
        guard velocity.isFinite, elapsed.isFinite else { return (0, 0) }
        guard elapsed > 0 else { return (0, velocity) }
        let decay = -1_000 * log(0.998)
        let envelope = exp(-decay * elapsed)
        return (velocity * -expm1(-decay * elapsed) / decay, velocity * envelope)
    }

    nonisolated static func rubberBand(_ distance: CGFloat, dimension: CGFloat) -> CGFloat {
        guard distance.isFinite, dimension.isFinite, dimension > 0 else { return 0 }
        return distance * 0.55 / (1 + 0.55 * abs(distance) / dimension)
    }

    nonisolated static func targets(
        distance: Int?, isActive: Bool, isBackground: Bool, isBrowsing: Bool,
        reduceMotion: Bool, increasedContrast: Bool, isAccessibilitySize: Bool, style: LyricsStyle
    ) -> Appearance {
        let contrast = LyricsContrastStyle(isIncreased: increasedContrast)
        let blur: CGFloat
        if !isActive, !isBrowsing, !reduceMotion, !increasedContrast, !isAccessibilitySize, let distance {
            blur = CGFloat(min(4, max(0, distance))) * 1.25
        } else {
            blur = 0
        }
        let opacity: Double
        switch style {
        case .soft:
            opacity = contrast.lineOpacity(isActive ? LyricsStyle.softActiveOpacity : LyricsStyle.softInactiveOpacity)
        case .standard:
            opacity = contrast.lineOpacity(
                isActive ? (isBackground ? 0.8 : 1) : (isBackground ? 0.3 : LyricsStyle.inactiveOpacity))
        }
        return Appearance(blur: blur, opacity: opacity, scale: 1)
    }

    /// Sung background vocals stay lit with their lead, including after their own interval ends.
    nonisolated static func backgroundIsLit(
        isBackground: Bool, hasCurrentLine: Bool, timelineIsActive: Bool,
        start: TimeInterval?, position: TimeInterval, sharesCurrentGroup: Bool
    ) -> Bool {
        guard isBackground, hasCurrentLine else { return false }
        if timelineIsActive { return true }
        guard let start, start <= position else { return false }
        return sharesCurrentGroup
    }

    private var maximumOffset: CGFloat { max(0, contentHeight - viewportSize.height) }
    private var rubberBandDimension: CGFloat { max(1, viewportSize.height) }

    private func finiteNonnegative(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }

    private func clampedOffset(_ offset: CGFloat) -> CGFloat { min(maximumOffset, max(0, offset)) }

    private func applyFollow(first: Int, last: Int, at time: TimeInterval, motion: Motion) {
        guard rows.indices.contains(first), rows.indices.contains(last) else { return }
        applyOffset(followOffset(first: first, last: last), at: time, motion: motion)
    }

    private func followOffset(first: Int, last: Int, adjustment: CGFloat? = nil) -> CGFloat {
        guard rows.indices.contains(first), rows.indices.contains(last) else { return 0 }
        let top = rows[first].top
        let height = rows[last].top + rows[last].height - top
        let offset: CGFloat
        if let accessibilityTopInset {
            offset = top - accessibilityTopInset
        } else {
            // A line of several rows moves up as far as it must to end above the fade, and no higher than the top.
            let reading = max(coveredHeight, (visibleHeight - height) * readingFraction)
            // Below the Up Next card it may reach a third into the fade: that is the space under its last row, and
            // the card would lie over its first one otherwise.
            let fade = coveredHeight > 0 ? fadeHeight * 2 / 3 : fadeHeight
            offset = top - max(0, min(reading, visibleHeight - fade - height))
        }
        return clampedOffset(offset + (adjustment ?? followOffsetAdjustment))
    }

    private func applyOffset(_ offset: CGFloat, at time: TimeInterval, motion: Motion) {
        for index in rows.indices {
            let target = Double(rows[index].top - offset)
            let feel: LyricsSpring.Feel
            let delay: TimeInterval
            switch motion {
            case .immediate:
                rows[index].pendingY = nil
                rows[index].y.reset(to: target)
                rows[index].yStartTime = time
                continue
            case .wave(let currentRow, let firstVisibleRow, let response):
                feel = LyricsSpring.Feel(
                    response: response.isFinite && response > 0 ? response : LyricsLineTransition.response,
                    dampingRatio: LyricsLineTransition.dampingFraction
                )
                delay = LyricsLineTransition.delay(
                    forRow: index, currentRow: currentRow, firstVisibleRow: firstVisibleRow)
            case .jump:
                feel = Self.jumpFeel
                delay = 0
            case .follow:
                feel = Self.followFeel
                delay = 0
            }
            if delay > 0 {
                if (rows[index].pendingY ?? rows[index].y.target) != target {
                    rows[index].pendingY = target
                    rows[index].pendingFeel = feel
                    rows[index].yStartTime = time + delay
                }
            } else {
                rows[index].pendingY = nil
                rows[index].y.retarget(target, feel: feel)
                rows[index].yStartTime = time
            }
        }
    }

    private func absorbPan() {
        guard panTranslation != 0 else { return }
        for index in rows.indices { rows[index].y.translate(by: panTranslation, addingVelocity: 0) }
        panTranslation = 0
    }

    private func displayedOffset(forRaw offset: Double) -> Double {
        let maximum = Double(maximumOffset)
        if offset < 0 { return Double(Self.rubberBand(CGFloat(offset), dimension: rubberBandDimension)) }
        if offset > maximum {
            return maximum + Double(Self.rubberBand(CGFloat(offset - maximum), dimension: rubberBandDimension))
        }
        return offset
    }

    /// Inverting the resistance preserves the first pixel when a new drag catches a spring return.
    private func rawOffset(forDisplayed offset: Double) -> Double {
        let maximum = Double(maximumOffset)
        let boundary = offset < 0 ? 0 : maximum
        guard offset < 0 || offset > maximum else { return offset }
        let dimension = Double(rubberBandDimension)
        let distance = offset - boundary
        let magnitude = min(abs(distance), dimension * (1 - 0.000_001))
        let rawDistance = magnitude / (0.55 * (1 - magnitude / dimension))
        return boundary + (distance < 0 ? -rawDistance : rawDistance)
    }

    private func resistanceDerivative(atRaw offset: Double) -> Double {
        let maximum = Double(maximumOffset)
        let excess = offset < 0 ? -offset : max(0, offset - maximum)
        guard excess > 0 else { return 1 }
        let denominator = 1 + 0.55 * excess / Double(rubberBandDimension)
        return 0.55 / (denominator * denominator)
    }

    private func startMomentum(velocity: Double, at time: TimeInterval) {
        if currentRawOffset < 0 || currentRawOffset > Double(maximumOffset) {
            startReturn(at: time, velocity: velocity * resistanceDerivative(atRaw: currentRawOffset))
        } else if abs(velocity) <= Self.stoppingVelocity {
            absorbPan()
            interaction = .idle
        } else {
            interaction = .momentum
            momentumStartTime = time
            momentumOriginOffset = currentRawOffset
            momentumInitialVelocity = velocity
            momentumStopElapsed = log(abs(velocity) / Self.stoppingVelocity) / Self.momentumDecay
        }
    }

    private func advanceMomentum(to time: TimeInterval) {
        let elapsed = max(0, time - momentumStartTime)
        let boundary = momentumInitialVelocity > 0 ? 0 : Double(maximumOffset)
        let distanceToBoundary = momentumOriginOffset - boundary
        let remainder = 1 - Self.momentumDecay * distanceToBoundary / momentumInitialVelocity
        let edgeElapsed = remainder > 0 && remainder <= 1 ? -log(remainder) / Self.momentumDecay : .infinity
        // Solve the collision time so a sparse frame cadence reaches the same return spring.
        if edgeElapsed <= elapsed, edgeElapsed <= momentumStopElapsed {
            currentRawOffset = boundary
            panTranslation = panOriginOffset - boundary
            let velocity = Self.momentum(velocity: momentumInitialVelocity, elapsed: edgeElapsed).velocity
            startReturn(at: momentumStartTime + edgeElapsed, velocity: velocity)
            return
        }
        let sample = Self.momentum(velocity: momentumInitialVelocity, elapsed: min(elapsed, momentumStopElapsed))
        currentRawOffset = momentumOriginOffset - sample.distance
        panTranslation = panOriginOffset - currentRawOffset
        if elapsed >= momentumStopElapsed {
            absorbPan()
            interaction = .idle
        }
    }

    private func startReturn(at time: TimeInterval, velocity: Double) {
        interaction = .returning
        returnStartTime = time
        let offset = panOriginOffset - panTranslation
        let target = panOriginOffset - Double(clampedOffset(CGFloat(offset)))
        returnSpring.reset(to: panTranslation, velocity: velocity)
        returnSpring.retarget(target, feel: Self.followFeel)
    }
}
