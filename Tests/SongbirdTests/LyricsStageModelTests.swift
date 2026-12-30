import Foundation
import LyricsKit
import Observation
import SwiftUI
import Testing
import os

@MainActor
struct LyricsStageModelTests {
    private func makeRowStates(_ lyrics: Lyrics, groupIDs: [Int]? = nil) -> [LyricsStageRowState] {
        lyrics.lines.enumerated().map { index, line in
            LyricsStageRowState(
                index: index, groupID: groupIDs?[index] ?? index,
                isBackground: line.part == .background, start: line.start
            )
        }
    }

    private func updateRows(
        _ rows: [LyricsStageRowState], current: Int?, groupID: Int?, intro: Int? = nil,
        position: TimeInterval, timeline: LyricsTimeline
    ) {
        for row in rows {
            row.update(current: current, currentGroupID: groupID, intro: intro, position: position, timeline: timeline)
        }
    }

    private func observeRows(_ rows: [LyricsStageRowState]) -> OSAllocatedUnfairLock<[Int]> {
        let changes = OSAllocatedUnfairLock(initialState: [Int]())
        for (order, row) in rows.enumerated() {
            withObservationTracking {
                _ = row.isCurrent
                _ = row.isActive
                _ = row.isEmphasized
            } onChange: {
                changes.withLock { $0.append(order) }
            }
        }
        return changes
    }

    @Test func lineSelectionInvalidatesOnlyTheOutgoingAndIncomingRows() {
        let lyrics = Lyrics(
            timing: .line,
            lines: (0..<12).map { index in
                LyricLine(id: index, start: Double(index * 4), end: Double((index + 1) * 4), text: "Line \(index)")
            })
        let timeline = LyricsTimeline(lyrics: lyrics)
        let rows = makeRowStates(lyrics)
        updateRows(rows, current: 4, groupID: 4, position: 17, timeline: timeline)
        let changes = observeRows(rows)

        updateRows(rows, current: 5, groupID: 5, position: 21, timeline: timeline)

        #expect(changes.withLock { $0.sorted() } == [4, 5])
        #expect(!rows[4].isActive && !rows[4].isEmphasized && !rows[4].isCurrent)
        #expect(rows[5].isActive && rows[5].isEmphasized && rows[5].isCurrent)
        let repeatedChanges = observeRows(rows)
        updateRows(rows, current: 5, groupID: 5, position: 22, timeline: timeline)
        #expect(repeatedChanges.withLock { $0.isEmpty })
    }

    @Test func backgroundRowsChangeWithTheirLeadAndStayLitAfterTheirWordsEnd() {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(id: 0, start: 0, end: 6, text: "First lead"),
                LyricLine(id: 1, start: 1, end: 2, text: "First harmony", part: .background),
                LyricLine(id: 2, start: 6, end: 10, text: "Second lead"),
                LyricLine(id: 3, start: 6, end: 7, text: "Second harmony", part: .background),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let rows = makeRowStates(lyrics, groupIDs: [0, 0, 2, 2])
        updateRows(rows, current: 0, groupID: 0, position: 5, timeline: timeline)
        #expect(rows[1].isActive)
        #expect(!rows[3].isActive)
        let changes = observeRows(rows)

        updateRows(rows, current: 2, groupID: 2, position: 6, timeline: timeline)

        #expect(changes.withLock { $0.sorted() } == [0, 1, 2, 3])
        #expect(!rows[0].isActive && !rows[1].isActive)
        #expect(rows[2].isActive && rows[3].isActive)
        #expect(!rows[3].isCurrent)
        let heldChanges = observeRows(rows)
        updateRows(rows, current: 2, groupID: 2, position: 8, timeline: timeline)
        #expect(rows[3].isActive)
        #expect(heldChanges.withLock { $0.isEmpty })
    }

    @Test func overlappingBackgroundsRemainLitAcrossALeadChange() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 6, text: "First voice"),
                LyricLine(id: 1, start: 1, end: 8, text: "Overlapping harmony", part: .background),
                LyricLine(id: 2, start: 6, end: 10, text: "Second voice"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let rows = makeRowStates(lyrics, groupIDs: [0, 0, 2])
        updateRows(rows, current: 0, groupID: 0, position: 5, timeline: timeline)
        let changes = observeRows(rows)

        updateRows(rows, current: 2, groupID: 2, position: 6, timeline: timeline)

        #expect(changes.withLock { $0.sorted() } == [0, 2])
        #expect(rows[1].isActive)
        let endChanges = observeRows(rows)
        updateRows(rows, current: 2, groupID: 2, position: 8, timeline: timeline)
        #expect(endChanges.withLock { $0 } == [1])
        #expect(!rows[1].isActive)
    }

    @Test func bothVoicesOfADuetStayLitWhileBothAreSung() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 6, text: "First voice"),
                LyricLine(id: 1, start: 4, end: 10, text: "Second voice"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let rows = makeRowStates(lyrics, groupIDs: [0, 1])
        updateRows(rows, current: 1, groupID: 1, position: 5, timeline: timeline)
        #expect(rows[0].isActive && rows[1].isActive)
        #expect(!rows[0].isCurrent && rows[1].isCurrent)
        updateRows(rows, current: 1, groupID: 1, position: 6, timeline: timeline)
        #expect(!rows[0].isActive && rows[1].isActive)
    }

    @Test func introEmphasisDoesNotInvalidateCurrentLineColor() {
        let lyrics = Lyrics(timing: .line, lines: [LyricLine(id: 0, start: 3, end: 6, text: "Opening line")])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let rows = makeRowStates(lyrics)
        let colorChanges = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = rows[0].isCurrent
        } onChange: {
            colorChanges.withLock { $0 += 1 }
        }

        updateRows(rows, current: nil, groupID: nil, intro: 0, position: 0, timeline: timeline)

        #expect(rows[0].isEmphasized)
        #expect(!rows[0].isActive)
        #expect(colorChanges.withLock { $0 } == 0)
        let changes = observeRows(rows)
        updateRows(rows, current: nil, groupID: nil, position: 1, timeline: timeline)
        #expect(changes.withLock { $0 } == [0])
        #expect(!rows[0].isEmphasized)
        #expect(colorChanges.withLock { $0 } == 0)
    }

    @Test func announcementsDoNotInvalidateBrowsingControls() {
        let following = LyricsStageFollowingState()
        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = following.isBrowsing
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        let first = following.shouldAnnounce(4, voiceOverIsRunning: true, isVisible: true)
        let repeated = following.shouldAnnounce(4, voiceOverIsRunning: true, isVisible: true)
        following.resetAnnouncements()
        let reset = following.shouldAnnounce(4, voiceOverIsRunning: true, isVisible: true)

        #expect(first && !repeated && reset)
        #expect(changes.withLock { $0 } == 0)
        following.beginBrowsing()
        #expect(changes.withLock { $0 } == 1)
        #expect(following.snapshot.isBrowsing)
    }

    @Test func followingSnapshotsPreserveAnnouncementPausingAndExplicitResume() {
        let original = LyricsStageFollowingState()
        original.beginBrowsing()
        let following = LyricsStageFollowingState()
        following.restore(original.snapshot)

        let blockedResume = following.resumeAutomatically(accessibilityInteractionIsActive: true)
        #expect(!blockedResume && following.isBrowsing)
        let resumed = following.resumeAutomatically(accessibilityInteractionIsActive: false)
        #expect(resumed && !following.isBrowsing)
        let pausedAnnouncement = following.shouldAnnounce(5, voiceOverIsRunning: true, isVisible: true)
        #expect(!pausedAnnouncement)
        following.followPlayback()
        let announcement = following.shouldAnnounce(5, voiceOverIsRunning: true, isVisible: true)
        #expect(announcement)
    }

    @Test func followIndicatorChangesOnlyWhenItsDrawingChanges() {
        let following = LyricsStageFollowingState()
        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = following.currentLineIsAbove
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        following.pointArrow(up: false)
        #expect(changes.withLock { $0 } == 0)
        following.pointArrow(up: true)
        #expect(changes.withLock { $0 } == 1)
    }

    @Test func aThrowPassesTheLineBeingSungWithinOneFrame() {
        let model = makeModel(heights: Array(repeating: 40, count: 60))
        model.follow(firstRow: 20, lastRow: 20, at: 0, motion: .immediate)
        #expect(abs(model.distancePastRest(firstRow: 20, lastRow: 20)) < 1e-6)

        // Drawn toward the start, the line is below its place; thrown the other way it passes that place in the glide.
        model.beginPan(at: 0)
        model.pan(translation: 300, at: 0.1)
        #expect(abs(model.distancePastRest(firstRow: 20, lastRow: 20) + 300) < 1e-6)
        model.endPan(velocity: -2_000, at: 0.1)
        let restingTop = model.targetY(for: 20)
        var time = 0.1
        var flips = 0
        var wasAbove = false
        while model.isDecelerating {
            time += 1.0 / 120
            model.advance(to: time)
            let isAbove = model.distancePastRest(firstRow: 20, lastRow: 20) > 0
            #expect(isAbove == (model.frame(at: 20).minY < 168))
            if isAbove != wasAbove { flips += 1 }
            wasAbove = isAbove
        }
        #expect(restingTop > 168 && flips == 1 && wasAbove)
    }

    @Test func atTheStartOfASongTheFirstLinesPlaceIsWhereItStands() {
        let model = makeModel()
        model.follow(firstRow: 0, lastRow: 0, at: 0, motion: .immediate)
        #expect(model.distancePastRest(firstRow: 0, lastRow: 0) == 0)
        model.beginPan(at: 0)
        model.pan(translation: -50, at: 0.1)
        #expect(model.distancePastRest(firstRow: 0, lastRow: 0) > 0)
    }

    @Test func aLineIsNearOnScreenAndOneLinePastItsEdge() {
        let model = makeModel()
        model.follow(firstRow: 4, lastRow: 4, at: 0, motion: .immediate)
        #expect(model.isNear(firstRow: 4, lastRow: 4))
        model.beginPan(at: 0)
        model.pan(translation: -230, at: 0.1)
        #expect(model.isNear(firstRow: 4, lastRow: 4))
        model.pan(translation: -270, at: 0.2)
        #expect(!model.isNear(firstRow: 4, lastRow: 4))
        #expect(!model.isNear(firstRow: 99, lastRow: 99))
    }

    @Test func aRestoredPlaceCountsAsLeftAloneFromThenOn() {
        let model = makeModel()
        model.restoreScrollOffset(120, at: 5)
        #expect(model.scrollingIdleSince == 5)
    }

    private func makeModel(
        heights: [CGFloat] = Array(repeating: 40, count: 12), spacing: CGFloat = 26,
        accessibilityTopInset: CGFloat? = nil
    ) -> LyricsStageModel {
        let model = LyricsStageModel()
        model.configure(rows: heights.map { _ in .init(spacingAfter: spacing) })
        for index in heights.indices { model.setHeight(heights[index], at: index) }
        model.setViewport(
            size: CGSize(width: 390, height: 600), leadingPadding: 24, columnWidth: 344,
            topPadding: 12, bottomPadding: 600, readingFraction: 0.3,
            accessibilityTopInset: accessibilityTopInset, at: 0
        )
        model.finishMeasurements(at: 0, animated: false)
        return model
    }

    @Test func followingUsesTheMeasuredGroupAndReadingAnchor() {
        let model = makeModel()
        model.follow(firstRow: 4, lastRow: 5, at: 0, motion: .immediate)

        // The 106-point group aligns the same fractional point as native scrollTo(anchor:).
        #expect(abs(model.targetY(for: 4) - 148.2) < 1e-9)
        #expect(abs(model.targetY(for: 5) - 214.2) < 1e-9)
        #expect(model.frame(at: 4).minX == 24)
        #expect(model.frame(at: 4).width == 344)
        #expect(!model.isMoving)
    }

    @Test(arguments: [(40, 78), (200, 30), (220, 16), (280, 0), (400, 0)] as [(CGFloat, CGFloat)])
    func aLongLineEndsAboveTheFadeOfTheVisiblePart(height: CGFloat, expected: CGFloat) {
        let model = LyricsStageModel()
        model.configure(rows: (0..<6).map { _ in .init(spacingAfter: 26) })
        for index in 0..<6 { model.setHeight(index == 2 ? height : 40, at: index) }
        model.setViewport(
            size: CGSize(width: 390, height: 600), leadingPadding: 24, columnWidth: 344,
            topPadding: 12, bottomPadding: 600, readingFraction: 0.3, visibleHeight: 300, fadeHeight: 64,
            accessibilityTopInset: nil, at: 0
        )
        model.finishMeasurements(at: 0, animated: false)
        model.follow(firstRow: 2, lastRow: 2, at: 0, motion: .immediate)

        #expect(abs(model.targetY(for: 2) - expected) < 1e-9)
    }

    /// The card that names the next song covers 74 points: enough of a small pane to hide the line being sung.
    @Test(arguments: [(160, 40, 74), (160, 80, 60), (160, 130, 10), (600, 40, 168)] as [(CGFloat, CGFloat, CGFloat)])
    func theLineBeingSungStaysBelowWhatCoversTheTop(visible: CGFloat, height: CGFloat, expected: CGFloat) {
        let model = LyricsStageModel()
        model.configure(rows: (0..<6).map { _ in .init(spacingAfter: 26) })
        for index in 0..<6 { model.setHeight(index == 3 ? height : 40, at: index) }
        model.setViewport(
            size: CGSize(width: 390, height: 600), leadingPadding: 24, columnWidth: 344,
            topPadding: 86, bottomPadding: 600, readingFraction: 0.3, visibleHeight: visible, fadeHeight: 30,
            coveredHeight: 74, accessibilityTopInset: nil, at: 0
        )
        model.finishMeasurements(at: 0, animated: false)
        model.follow(firstRow: 3, lastRow: 3, at: 0, motion: .immediate)

        #expect(abs(model.targetY(for: 3) - expected) < 1e-9)
    }

    @Test func beginningAndEndClampToTheContentBounds() {
        let model = makeModel()
        model.follow(firstRow: 0, lastRow: 0, at: 0, motion: .immediate)
        #expect(model.scrollOffset == 0)
        #expect(model.targetY(for: 0) == 12)

        model.restoreScrollOffset(100_000, at: 0)
        #expect(model.scrollOffset == model.contentHeight - 600)
        model.restoreScrollOffset(-100, at: 0)
        #expect(model.scrollOffset == 0)
    }

    @Test func accessibilityPlacesTheCurrentLineBelowTheTopMask() {
        let model = makeModel(accessibilityTopInset: 56)
        model.follow(firstRow: 4, lastRow: 5, at: 0, motion: .immediate)

        #expect(model.targetY(for: 4) == 56)
        #expect(model.targetY(for: 5) == 122)
    }

    @Test func measuredHeightChangesRecomputeTargets() {
        let model = makeModel()
        model.follow(firstRow: 4, lastRow: 4, at: 0, motion: .immediate)
        let previousHeight = model.contentHeight
        model.setHeight(100, at: 4)
        model.finishMeasurements(at: 0, animated: false)

        #expect(abs(model.targetY(for: 4) - 150) < 1e-9)
        #expect(abs(model.targetY(for: 5) - 276) < 1e-9)
        #expect(model.contentHeight == previousHeight + 60)
    }

    @Test func waveStartsAtTheTopVisibleRowThenPassesTheCurrentLine() {
        let model = makeModel()
        model.follow(firstRow: 3, lastRow: 3, at: 0, motion: .immediate)
        let before = (0..<model.rowCount).map { model.frame(at: $0).minY }
        model.follow(firstRow: 4, lastRow: 4, at: 1, motion: .wave(currentRow: 4, firstVisibleRow: 2, response: 0.4))

        model.advance(to: 1.02)
        #expect(model.frame(at: 2).minY < before[2])
        #expect(model.frame(at: 3).minY == before[3])
        #expect(model.frame(at: 4).minY == before[4])

        model.advance(to: 1.04)
        #expect(model.frame(at: 3).minY < before[3])
        #expect(model.frame(at: 4).minY == before[4])

        model.advance(to: 1.08)
        #expect(model.frame(at: 4).minY < before[4])
        #expect(model.frame(at: 5).minY == before[5])

        model.advance(to: 1.11)
        #expect(model.frame(at: 5).minY < before[5])
        #expect(model.frame(at: 6).minY == before[6])
        #expect(abs(LyricsLineTransition.delay(forRow: 5, currentRow: 4, firstVisibleRow: 2) - 0.105) < 1e-9)
        #expect(abs(LyricsLineTransition.delay(forRow: 6, currentRow: 4, firstVisibleRow: 2) - 0.13825) < 1e-9)
    }

    @Test func spacingChangesKeepTheReadingAnchorInPlace() {
        let model = makeModel()
        model.follow(firstRow: 4, lastRow: 4, at: 0, motion: .immediate)
        for index in 0..<model.rowCount { model.setSpacing(20.28, after: index) }
        model.finishMeasurements(at: 0, animated: false)

        #expect(abs(model.targetY(for: 4) - 168) < 1e-9)
        #expect(abs(model.targetY(for: 5) - model.targetY(for: 4) - 60.28) < 1e-9)
    }

    @Test func rapidRetargetKeepsEveryDrawnPosition() {
        let model = makeModel()
        model.follow(firstRow: 3, lastRow: 3, at: 0, motion: .immediate)
        model.follow(firstRow: 4, lastRow: 4, at: 1, motion: .wave(currentRow: 4, firstVisibleRow: 2, response: 0.4))
        model.advance(to: 1.18)
        let before = (0..<model.rowCount).map { model.frame(at: $0) }
        let response = LyricsLineTransition.springResponse(after: 0.18)
        model.follow(
            firstRow: 5, lastRow: 5, at: 1.18, motion: .wave(currentRow: 5, firstVisibleRow: 2, response: response))

        #expect(response == LyricsLineTransition.rapidResponse)
        for index in before.indices { #expect(model.frame(at: index) == before[index]) }
        model.advance(to: 4)
        #expect(abs(model.frame(at: 5).minY - model.targetY(for: 5)) < 0.001)
    }

    @Test func measurementDuringAWaveDoesNotJumpOrRestartIt() {
        let model = makeModel()
        model.follow(firstRow: 3, lastRow: 3, at: 0, motion: .immediate)
        model.follow(firstRow: 4, lastRow: 4, at: 1, motion: .wave(currentRow: 4, firstVisibleRow: 2, response: 0.4))
        model.advance(to: 1.18)
        let before = model.frame(at: 4).minY
        model.setHeight(80, at: 4)
        model.finishMeasurements(at: 1.18, animated: false)

        #expect(model.frame(at: 4).minY == before)
        model.advance(to: 1.20)
        #expect(model.frame(at: 4).minY != before)
    }

    @Test func rapidRetargetKeepsThePreviousWaveMovingDuringTheNewDelay() {
        let continuing = makeModel()
        let retargeted = makeModel()
        for model in [continuing, retargeted] {
            model.follow(firstRow: 3, lastRow: 3, at: 0, motion: .immediate)
            model.follow(
                firstRow: 4, lastRow: 4, at: 1, motion: .wave(currentRow: 4, firstVisibleRow: 2, response: 0.4))
            model.advance(to: 1.18)
        }
        retargeted.follow(
            firstRow: 5, lastRow: 5, at: 1.18, motion: .wave(currentRow: 5, firstVisibleRow: 2, response: 0.34))
        continuing.advance(to: 1.20)
        retargeted.advance(to: 1.20)

        #expect(abs(continuing.frame(at: 4).minY - retargeted.frame(at: 4).minY) < 1e-9)
        retargeted.advance(to: 4)
        #expect(abs(retargeted.frame(at: 5).minY - retargeted.targetY(for: 5)) < 0.0001)
    }

    @Test func activationEasesBlurAwayWhileRetainingOpacityAndScaleContinuity() {
        let model = makeModel()
        model.setAppearance(.init(blur: 5, opacity: 0.22, scale: 0.97), for: 4, at: 0, style: .soft)
        model.advance(to: 0.2)
        let before = model.appearance(at: 4)
        model.setAppearance(.init(blur: 0, opacity: 0.85, scale: 1), for: 4, at: 0.2, style: .soft, isActive: true)
        let after = model.appearance(at: 4)

        // Sharp in one frame, the line popped ahead of its own rise and fade.
        #expect(before.blur > 0)
        #expect(after.blur == before.blur)
        #expect(after.opacity == before.opacity)
        #expect(after.scale == before.scale)
        model.advance(to: 0.3)
        let easing = model.appearance(at: 4).blur
        #expect(easing > 0 && easing < before.blur)
        model.advance(to: 5)
        #expect(model.appearance(at: 4).blur < 0.0001)
        #expect(abs(model.appearance(at: 4).opacity - 0.85) < 0.0001)
        #expect(!model.isMoving)
    }

    @Test func aLineMadeCurrentWithoutMotionIsSharpAtOnce() {
        // A seek, the first presentation, Reduce Motion: nothing eases, and the current line is never left blurred.
        let model = makeModel()
        model.setAppearance(.init(blur: 5, opacity: 0.22, scale: 0.97), for: 4, at: 0, style: .soft, immediate: true)
        model.setAppearance(
            .init(blur: 5, opacity: 0.85, scale: 1), for: 4, at: 0.1, style: .soft, isActive: true, immediate: true)
        #expect(model.appearance(at: 4).blur == 0)
        model.setAppearance(.init(blur: 5, opacity: 0.22, scale: 0.97), for: 3, at: 0.1, style: .soft, immediate: true)
        model.setAppearance(
            .init(blur: 0, opacity: 0.85, scale: 1), for: 3, at: 0.2, style: .soft, isActive: true, reduceMotion: true)
        #expect(model.appearance(at: 3).blur == 0)
    }

    @Test(arguments: [false, true])
    func standardOpacityUsesAQuarterSecondEaseInOut(isActive: Bool) {
        let model = makeModel()
        let start = isActive ? LyricsStyle.inactiveOpacity : 1
        let end = isActive ? 1 : LyricsStyle.inactiveOpacity
        model.setAppearance(.init(opacity: start), for: 4, at: 0, immediate: true)
        model.setAppearance(.init(opacity: end), for: 4, at: 1, style: .standard, isActive: isActive)

        // Quarter points of the standard ease-in-out cubic.
        for (elapsed, progress) in [(0.0625, 0.1291619), (0.125, 0.5), (0.1875, 0.8708381), (0.25, 1.0)] {
            model.advance(to: 1 + elapsed)
            #expect(abs(model.appearance(at: 4).opacity - (start + (end - start) * progress)) < 0.00001)
        }
        #expect(model.appearance(at: 4).opacity == end)
        #expect(!model.isMoving)
    }

    @Test(arguments: [false, true])
    func softOpacityUsesTheActivitySpecificEaseInOut(isActive: Bool) {
        let model = makeModel()
        let start = isActive ? LyricsStyle.softInactiveOpacity : LyricsStyle.softActiveOpacity
        let end = isActive ? LyricsStyle.softActiveOpacity : LyricsStyle.softInactiveOpacity
        let duration = isActive ? LyricsStyle.softFadeIn : LyricsStyle.softFadeOut
        model.setAppearance(.init(opacity: start), for: 4, at: 0, immediate: true)
        model.setAppearance(.init(opacity: end), for: 4, at: 0, style: .soft, isActive: isActive)

        for (fraction, progress) in [(0.25, 0.1291619), (0.5, 0.5), (0.75, 0.8708381), (1.0, 1.0)] {
            model.advance(to: duration * fraction)
            #expect(abs(model.appearance(at: 4).opacity - (start + (end - start) * progress)) < 0.00001)
        }
        #expect(model.appearance(at: 4).opacity == end)
        #expect(!model.isMoving)
    }

    @Test func softFadeDurationFollowsActivityWhenContrastRaisesInactiveOpacity() {
        let model = makeModel()
        model.setAppearance(.init(opacity: LyricsStyle.softInactiveOpacity), for: 4, at: 0, immediate: true)
        model.setAppearance(.init(opacity: 0.6), for: 4, at: 0, style: .soft, isActive: false)
        model.advance(to: LyricsStyle.softFadeOut / 2)

        #expect(abs(model.appearance(at: 4).opacity - 0.41) < 0.00001)
    }

    @Test func rapidOpacityChangesStartANewEaseFromTheDrawnValue() {
        let model = makeModel()
        model.setAppearance(.init(opacity: 0.2), for: 4, at: 0, immediate: true)
        model.setAppearance(.init(opacity: 1), for: 4, at: 1, style: .standard, isActive: true)
        model.advance(to: 1.0625)
        let before = model.appearance(at: 4).opacity
        model.setAppearance(.init(opacity: 0.2), for: 4, at: 1.0625, style: .standard)

        #expect(model.appearance(at: 4).opacity == before)
        model.advance(to: 1.1875)
        #expect(abs(model.appearance(at: 4).opacity - (before + 0.2) / 2) < 0.00001)
        model.advance(to: 1.3125)
        #expect(model.appearance(at: 4).opacity == 0.2)
        #expect(!model.isMoving)
    }

    @Test func unchangedOpacityTargetsDoNotRestartTheEase() {
        let model = makeModel()
        model.setAppearance(.init(opacity: 0.5), for: 4, at: 1, style: .standard)
        model.setAppearance(.init(opacity: 0.5), for: 4, at: 1.125, style: .standard)
        model.advance(to: 1.25)

        #expect(model.appearance(at: 4).opacity == 0.5)
        #expect(!model.isMoving)
    }

    @Test func returningToTheDrawnOpacityImmediatelySettlesTheFade() {
        let model = makeModel()
        model.setAppearance(.init(opacity: 0.5), for: 4, at: 1, style: .standard)
        model.setAppearance(.init(opacity: 1), for: 4, at: 1, style: .standard, isActive: true)

        #expect(model.appearance(at: 4).opacity == 1)
        #expect(!model.isMoving)
    }

    @Test func blurAndScaleUseTheNativeSmoothLineTransition() {
        let model = makeModel()
        model.setAppearance(.init(blur: 5, scale: 0.97), for: 4, at: 0, immediate: true)
        model.setAppearance(.init(blur: 0, scale: 1), for: 4, at: 0)
        let spring = SwiftUI.Spring.smooth(duration: LyricsLineTransition.duration)

        for elapsed in [0.02, 0.1, 0.2, 0.4] {
            model.advance(to: elapsed)
            let progress = spring.value(target: 1.0, time: elapsed)
            #expect(abs(Double(model.appearance(at: 4).blur) - 5 * (1 - progress)) < 0.00001)
            #expect(abs(Double(model.appearance(at: 4).scale) - (0.97 + 0.03 * progress)) < 0.00001)
        }
    }

    @Test func onlyVerticalMovementWaitsForTheRowWaveDelay() {
        let model = makeModel()
        model.follow(firstRow: 3, lastRow: 3, at: 0, motion: .immediate)
        let indices = [2, 4, 6]
        for index in indices {
            model.setAppearance(.init(blur: 5, opacity: 0.22, scale: 0.97), for: index, at: 0, immediate: true)
        }
        let before = indices.map { model.frame(at: $0).minY }
        model.follow(firstRow: 4, lastRow: 4, at: 1, motion: .wave(currentRow: 4, firstVisibleRow: 2, response: 0.4))
        for index in indices {
            model.setAppearance(
                .init(blur: 0, opacity: 0.85, scale: 1), for: index, at: 1, style: .soft, isActive: true)
        }
        model.advance(to: 1.01)
        let appearance = model.appearance(at: 2)

        #expect(appearance.blur < 5)
        #expect(appearance.opacity > 0.22)
        #expect(appearance.scale > 0.97)
        for index in indices {
            #expect(model.appearance(at: index).blur == appearance.blur)
            #expect(model.appearance(at: index).opacity == appearance.opacity)
            #expect(model.appearance(at: index).scale == appearance.scale)
        }
        #expect(model.frame(at: 2).minY < before[0])
        #expect(model.frame(at: 4).minY == before[1])
        #expect(model.frame(at: 6).minY == before[2])
    }

    @Test func aLineMadeCurrentAfterAHiddenOrInitialStateIsSharpAtOnce() {
        // The stage catches up without motion after it was hidden, and on its first presentation.
        let model = makeModel()
        model.setAppearance(.init(blur: 5, opacity: 0.22), for: 0, at: 0, immediate: true)
        #expect(model.appearance(at: 0).blur == 5)
        model.setAppearance(.init(blur: 0, opacity: 0.85), for: 0, at: 5, isActive: true, immediate: true)
        #expect(model.appearance(at: 0).blur == 0)
        model.advance(to: 5.01)
        #expect(model.appearance(at: 0).blur == 0)
    }

    @Test func reduceMotionSettlesAppearanceImmediately() {
        let model = makeModel()
        model.setAppearance(.init(blur: 5, opacity: 0.22, scale: 0.97), for: 4, at: 0)
        model.advance(to: 0.1)
        model.setAppearance(.init(blur: 0, opacity: 0.85, scale: 1), for: 4, at: 0.1, reduceMotion: true)

        #expect(model.appearance(at: 4).blur == 0)
        #expect(model.appearance(at: 4).opacity == 0.85)
        #expect(model.appearance(at: 4).scale == 1)
        #expect(!model.isMoving)
    }

    @Test func translationPreservesTheCapturedRowAnchorUntilTheNextLine() {
        let model = makeModel()
        model.follow(firstRow: 4, lastRow: 4, at: 0, motion: .immediate)
        let y = model.frame(at: 4).minY
        model.setHeight(100, at: 4)
        model.finishMeasurements(at: 0, animated: true)
        model.preserveAnchor(row: 4, screenY: y, at: 0, animated: true)
        model.advance(to: 3)

        #expect(abs(model.frame(at: 4).minY - y) < 0.0001)
        model.follow(firstRow: 5, lastRow: 5, at: 3, motion: .immediate)
        #expect(abs(model.frame(at: 5).minY - 168) < 0.0001)
    }

    /// Translating while scrolled away from the line being sung snapped the lyrics up and down.
    @Test func heightChangesWhileBrowsingKeepTheTopVisibleLineAndEaseTheRest() {
        let model = makeModel(heights: Array(repeating: 40, count: 40))
        model.follow(firstRow: 2, lastRow: 2, at: 0, motion: .immediate)
        // Scrolled far below the line being sung: row 18 is at the top of the screen.
        model.restoreScrollOffset(1_200, at: 0)
        let before = (0..<model.rowCount).map { model.frame(at: $0).minY }
        #expect(before[18] == 0)
        // Every line gains a translation.
        for index in 0..<model.rowCount { model.setHeight(64, at: index) }
        model.finishMeasurements(at: 0, animated: true)

        // Nothing has jumped, and the lines are on their way.
        for index in before.indices { #expect(abs(model.frame(at: index).minY - before[index]) < 0.0001) }
        #expect(model.isMoving)
        model.advance(to: 0.1)
        #expect(model.frame(at: 19).minY > before[19])
        #expect(model.frame(at: 19).minY < before[19] + 24)
        model.advance(to: 3)
        // The top line never moved; each one under it made room for the lines between.
        #expect(abs(model.frame(at: 18).minY - before[18]) < 0.0001)
        #expect(abs(model.frame(at: 19).minY - (before[19] + 24)) < 0.001)
        #expect(abs(model.frame(at: 21).minY - (before[21] + 72)) < 0.001)
        #expect(!model.isMoving)
    }

    @Test func heightChangesWhileBrowsingWithoutMotionLandAtOnce() {
        let model = makeModel(heights: Array(repeating: 40, count: 40))
        model.restoreScrollOffset(1_200, at: 0)
        let before = (0..<model.rowCount).map { model.frame(at: $0).minY }
        for index in 0..<model.rowCount { model.setHeight(64, at: index) }
        model.finishMeasurements(at: 0, animated: false)

        #expect(model.frame(at: 18).minY == before[18])
        #expect(model.frame(at: 19).minY == before[19] + 24)
        #expect(!model.isMoving)
    }

    @Test func momentumUsesTheSameDecayAtDifferentFrameCadences() {
        let whole = LyricsStageModel.momentum(velocity: 1_000, elapsed: 1)
        let first = LyricsStageModel.momentum(velocity: 1_000, elapsed: 0.25)
        let second = LyricsStageModel.momentum(velocity: first.velocity, elapsed: 0.75)
        #expect(abs(whole.velocity - 1_000 * pow(0.998, 1_000)) < 1e-9)
        #expect(abs(whole.distance - first.distance - second.distance) < 1e-9)

        let fast = makeModel()
        let slow = makeModel()
        for model in [fast, slow] {
            model.follow(firstRow: 4, lastRow: 4, at: 0, motion: .immediate)
            model.beginPan(at: 1)
            model.endPan(velocity: -400, at: 1)
        }
        for tick in 1...120 { fast.advance(to: 1 + Double(tick) / 120) }
        for tick in 1...60 { slow.advance(to: 1 + Double(tick) / 60) }
        #expect(abs(fast.scrollOffset - slow.scrollOffset) < 1e-8)
        #expect(fast.scrollOffset > 108)
    }

    @Test func rubberBandResistsBothEdgesAndReturnsToRest() {
        let positive = LyricsStageModel.rubberBand(120, dimension: 600)
        let negative = LyricsStageModel.rubberBand(-120, dimension: 600)
        #expect(positive > 0 && positive < 120)
        #expect(negative == -positive)
        #expect(LyricsStageModel.rubberBand(0, dimension: 600) == 0)

        let model = makeModel()
        model.follow(firstRow: 0, lastRow: 0, at: 0, motion: .immediate)
        model.beginPan(at: 1)
        model.pan(translation: 120, at: 1.1)
        #expect(abs(model.scrollOffset + positive) < 1e-9)
        model.endPan(velocity: 0, at: 1.1)
        model.advance(to: 4)
        #expect(abs(model.scrollOffset) < 0.0001)
        #expect(!model.isMoving)

        model.restoreScrollOffset(model.contentHeight - 600, at: 5)
        model.beginPan(at: 5)
        model.pan(translation: -120, at: 5.1)
        #expect(abs(model.scrollOffset - (model.contentHeight - 600) - positive) < 1e-9)
    }

    @Test func catchingMomentumWithAnotherPanDoesNotJump() {
        let model = makeModel()
        model.follow(firstRow: 4, lastRow: 4, at: 0, motion: .immediate)
        model.beginPan(at: 1)
        model.endPan(velocity: -500, at: 1)
        model.advance(to: 1.2)
        let before = model.frame(at: 4)
        model.beginPan(at: 1.2)
        model.pan(translation: 0, at: 1.2)

        #expect(model.frame(at: 4) == before)
        model.pan(translation: 10, at: 1.3)
        #expect(abs(model.frame(at: 4).minY - before.minY - 10) < 1e-9)
    }

    /// Back to current line during a throw stops the coasting at once and heads straight back.
    @Test func followingDuringAThrowTurnsBackAtOnce() {
        let model = makeModel()
        model.follow(firstRow: 4, lastRow: 4, at: 0, motion: .immediate)
        let resting = model.frame(at: 4).minY
        model.beginPan(at: 1)
        model.endPan(velocity: -1_500, at: 1)
        model.advance(to: 1.1)
        var previous = model.frame(at: 4).minY
        #expect(previous < resting)
        model.follow(firstRow: 4, lastRow: 4, at: 1.1, motion: .follow)
        for tick in 1...240 {
            model.advance(to: 1.1 + Double(tick) / 120)
            let now = model.frame(at: 4).minY
            #expect(now >= previous - 1e-9)
            previous = now
        }
        #expect(abs(previous - resting) < 0.5)
    }

    @Test func scrollingIdleTimeIsIndependentOfTheNextDisplayFrame() {
        let model = makeModel()
        model.follow(firstRow: 4, lastRow: 4, at: 0, motion: .immediate)
        model.beginPan(at: 1)
        model.endPan(velocity: 0, at: 1.05)
        model.advance(to: 1.2)

        #expect(model.scrollingIdleSince == 1.05)
        model.beginPan(at: 2)
        model.endPan(velocity: -400, at: 2)
        #expect(model.scrollingIdleSince == nil)
    }

    @Test func hitTestingPrefersActualRowsOverOverlappingExpandedTargets() {
        let model = makeModel(heights: [20, 20, 80], spacing: 6)
        model.follow(firstRow: 0, lastRow: 0, at: 0, motion: .immediate)

        #expect(model.hitTest(CGPoint(x: 40, y: 5)) == 0)
        #expect(model.hitTest(CGPoint(x: 40, y: 40)) == 1)
        #expect(model.hitTest(CGPoint(x: 40, y: 100)) == 2)
        #expect(model.hitTest(CGPoint(x: 23, y: 40)) == nil)
        #expect(model.hitTest(CGPoint(x: 369, y: 40)) == nil)
        #expect(model.hitTest(CGPoint(x: 40, y: 300)) == nil)
    }

    /// The space between two lines belongs to the nearer line, up to 32 points from it; further out is the empty
    /// space that shows or hides the controls.
    @Test func aTapBetweenTwoLinesGoesToTheNearerOne() {
        let model = makeModel(heights: [40, 40], spacing: 60)
        model.follow(firstRow: 0, lastRow: 0, at: 0, motion: .immediate)
        let first = model.frame(at: 0)
        let second = model.frame(at: 1)

        #expect(model.hitTest(CGPoint(x: 40, y: first.maxY + 10)) == 0)
        #expect(model.hitTest(CGPoint(x: 40, y: second.minY - 10)) == 1)
        #expect(model.hitTest(CGPoint(x: 40, y: second.maxY + 32)) == 1)
        #expect(model.hitTest(CGPoint(x: 40, y: second.maxY + 40)) == nil)
    }

    @Test func hitTestingFollowsMovingRowFrames() {
        let model = makeModel()
        model.follow(firstRow: 3, lastRow: 3, at: 0, motion: .immediate)
        model.follow(firstRow: 5, lastRow: 5, at: 1, motion: .jump)
        model.advance(to: 1.2)
        let frame = model.frame(at: 4)

        #expect(model.hitTest(CGPoint(x: frame.midX, y: frame.midY)) == 4)
    }

    @Test func blurAndOpacityRespectBrowsingMotionContrastAndTextSize() {
        func target(
            browsing: Bool = false, reduced: Bool = false, contrast: Bool = false, accessible: Bool = false
        ) -> LyricsStageModel.Appearance {
            LyricsStageModel.targets(
                distance: 3, isActive: false, isBackground: false, isBrowsing: browsing,
                reduceMotion: reduced, increasedContrast: contrast, isAccessibilitySize: accessible, style: .soft
            )
        }
        #expect(target().blur == 3.75)
        #expect(target().opacity == LyricsStyle.softInactiveOpacity)
        #expect(target(browsing: true).blur == 0)
        #expect(target(browsing: true).opacity == target().opacity)
        #expect(target(reduced: true).blur == 0)
        #expect(target(contrast: true).blur == 0)
        #expect(target(contrast: true).opacity == 0.6)
        #expect(target(accessible: true).blur == 0)
    }

    @Test func activeAndBackgroundTargetsMatchBothStyles() {
        for style in [LyricsStyle.standard, .soft] {
            for active in [true, false] {
                for background in [true, false] {
                    let target = LyricsStageModel.targets(
                        distance: 20, isActive: active, isBackground: background, isBrowsing: false,
                        reduceMotion: false, increasedContrast: false, isAccessibilitySize: false, style: style
                    )
                    let opacity =
                        style == .soft
                        ? (active ? 0.85 : 0.22)
                        : active ? (background ? 0.8 : 1) : (background ? 0.3 : LyricsStyle.inactiveOpacity)
                    #expect(target.blur == (active ? 0 : 5))
                    #expect(target.opacity == opacity)
                }
            }
        }
    }

    @Test func backgroundVocalsRemainLitWithTheirLeadAfterTheirWordsEnd() {
        func lit(
            active: Bool = false, start: TimeInterval? = 1, position: TimeInterval = 4, sameGroup: Bool = true,
            hasCurrent: Bool = true
        ) -> Bool {
            LyricsStageModel.backgroundIsLit(
                isBackground: true, hasCurrentLine: hasCurrent, timelineIsActive: active,
                start: start, position: position, sharesCurrentGroup: sameGroup
            )
        }
        #expect(lit())
        #expect(!lit(sameGroup: false))
        #expect(lit(active: true, sameGroup: false))
        #expect(!lit(start: 5))
        #expect(!lit(start: nil))
        #expect(!lit(hasCurrent: false))
    }
}
