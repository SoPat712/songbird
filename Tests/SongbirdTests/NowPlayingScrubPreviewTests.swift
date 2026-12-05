import Foundation
import Observation
import Synchronization
import Testing

struct NowPlayingScrubPreviewTests {
    @Test func dragKeepsItsIdentityWhileMovingInEitherDirection() {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: 45, timelineID: timelineID)
        let first = state.selection(playingPosition: 20, timelineID: timelineID)
        state.drag(to: 12, timelineID: timelineID)
        let backward = state.selection(playingPosition: 21, timelineID: timelineID)

        #expect(first.phase == .scrubbing)
        #expect(backward.isPreviewing)
        #expect(backward.id == first.id)
        #expect(state.position == 12)
    }

    @Test func committedSeekKeepsThePreviewUntilItsClockArrives() {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: 45, timelineID: timelineID)
        let dragging = state.selection(playingPosition: 20, timelineID: timelineID)
        state.finish(seeking: 46)
        let waiting = state.selection(playingPosition: 20.1, timelineID: timelineID)
        let landed = state.selection(playingPosition: 46, timelineID: UUID())

        #expect(!state.isScrubbing)
        #expect(state.position == 46)
        #expect(waiting.phase == .seeking)
        #expect(waiting.isPreviewing)
        #expect(waiting.id == dragging.id)
        #expect(landed.phase == .landed)
        #expect(!landed.isPreviewing)
        #expect(landed.lands(after: waiting))
    }

    @Test func seekLandingBeforeTheReleaseFrameStillAvoidsASecondScroll() {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: 45, timelineID: timelineID)
        let dragging = state.selection(playingPosition: 20, timelineID: timelineID)
        state.finish(seeking: 45)
        let landed = state.selection(playingPosition: 45, timelineID: UUID())

        #expect(landed.lands(after: dragging))
        #expect(!landed.lands(after: landed))
        #expect(!landed.lands(after: nil))
        #expect(!landed.lands(after: NowPlayingScrubState.Selection()))
    }

    @Test func cancellationDropsThePreviewWithoutWaitingForASeek() {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: 45, timelineID: timelineID)
        state.finish(seeking: nil)
        let cancelled = state.selection(playingPosition: 20, timelineID: timelineID)

        #expect(state.position == nil)
        #expect(!state.isScrubbing)
        #expect(cancelled.phase == .inactive)
        #expect(!cancelled.isPreviewing)
    }

    @Test func cancelledGestureStateCanBeFollowedByItsSeekInTheSameFrame() {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: 45, timelineID: timelineID)
        let dragging = state.selection(playingPosition: 20, timelineID: timelineID)
        state.finish(seeking: nil)
        state.finish(seeking: 46)
        let waiting = state.selection(playingPosition: 20, timelineID: timelineID)

        #expect(waiting.id == dragging.id)
        #expect(waiting.phase == .seeking)
        #expect(state.position == 46)
    }

    @Test func aNewScrubCannotLandThePreviousScrubsSeek() {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: 45, timelineID: timelineID)
        state.finish(seeking: 45)
        let previous = state.selection(playingPosition: 20, timelineID: timelineID)
        state.drag(to: 60, timelineID: timelineID)
        let next = state.selection(playingPosition: 20, timelineID: timelineID)
        state.finish(seeking: 60)
        let landed = state.selection(playingPosition: 60, timelineID: UUID())

        #expect(next.id != previous.id)
        #expect(!landed.lands(after: previous))
        #expect(landed.lands(after: next))
    }

    @Test func seekClockArrivingBeforeTheReleaseFrameKeepsThePreview() {
        let timelineID = UUID()
        let seekTimelineID = UUID()
        let entryID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: 45, timelineID: timelineID, entryID: entryID)
        let dragging = state.selection(playingPosition: 45, timelineID: seekTimelineID, entryID: entryID)
        state.drag(to: 46, timelineID: seekTimelineID, entryID: entryID)

        #expect(dragging.phase == .scrubbing)
        #expect(state.timelineID == timelineID)
        state.finish(seeking: 46)
        let landed = state.selection(playingPosition: 46, timelineID: seekTimelineID, entryID: entryID)
        #expect(landed.lands(after: dragging))
    }

    @Test func replacingThePlayingOccurrenceInvalidatesAnUnreleasedDrag() {
        var state = NowPlayingScrubState()
        state.drag(to: 45, timelineID: UUID(), entryID: UUID())
        let replaced = state.selection(playingPosition: 0, timelineID: UUID(), entryID: UUID())

        #expect(replaced.phase == .inactive)
        #expect(!replaced.isPreviewing)
    }

    @Test func fixtureSeeksLandWhenTheFixedPositionMatches() {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: 5.5, timelineID: nil)
        let dragging = state.selection(playingPosition: 5.5, timelineID: timelineID)
        state.finish(seeking: 6)
        let waiting = state.selection(playingPosition: 5.5, timelineID: timelineID)
        let landed = state.selection(playingPosition: 6, timelineID: timelineID)

        #expect(dragging.isPreviewing)
        #expect(waiting.isPreviewing)
        #expect(landed.lands(after: waiting))
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func invalidPositionsCannotEnterThePreview(position: Double) {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: position, timelineID: timelineID)
        let initial = state.selection(playingPosition: 20, timelineID: timelineID)
        state.drag(to: 45, timelineID: timelineID)
        state.finish(seeking: position)
        let finished = state.selection(playingPosition: 20, timelineID: timelineID)

        #expect(initial.phase == .inactive)
        #expect(finished.phase == .inactive)
        #expect(state.position == nil)
    }

    @Test func seekingToTheStartRetainsAValidZeroPosition() {
        let timelineID = UUID()
        var state = NowPlayingScrubState()
        state.drag(to: -1, timelineID: timelineID)
        #expect(state.position == 0)
        state.finish(seeking: 0)
        let waiting = state.selection(playingPosition: 20, timelineID: timelineID)
        let landed = state.selection(playingPosition: 0, timelineID: timelineID)

        #expect(waiting.isPreviewing)
        #expect(landed.lands(after: waiting))
    }

    @Test @MainActor func unchangedFramesDoNotPublishObservationChanges() {
        let preview = NowPlayingScrubPreview()
        let changes = Mutex(0)
        var state = NowPlayingScrubState()
        withObservationTracking {
            _ = preview.state
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        preview.publish(state)
        #expect(changes.withLock { $0 } == 0)
        state.drag(to: 45, timelineID: UUID())
        preview.publish(state)
        #expect(changes.withLock { $0 } == 1)

        withObservationTracking {
            _ = preview.state
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        preview.publish(state)
        #expect(changes.withLock { $0 } == 1)
        state.finish(seeking: 45)
        preview.publish(state)
        #expect(changes.withLock { $0 } == 2)
    }
}
