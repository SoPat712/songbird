import SongbirdModels
import Foundation
import PlaybackEngine
import Testing

struct QueueTransitionDecisionTests {
    private func tracks(_ ids: [String]) -> [PlayableTrack] {
        ids.map { PlayableTrack(id: $0, title: "Song \($0)", artist: "Juno Reyes") }
    }

    private func firstUpcomingID(in queue: PlayQueue) -> UUID? {
        queue.playingNext.first?.id ?? queue.continuePlaying.first?.id ?? queue.autoplay.first?.id
    }

    @Test(arguments: [false, true])
    func nextMovesTheFirstUpcomingRow(userInitiated: Bool) throws {
        var queue = PlayQueue()
        queue.start(tracks(["current", "context"]))
        queue.playNext(tracks(["next", "tail"]))
        let before = queue
        let rowID = try #require(before.playingNext.first?.id)

        queue.advance(userInitiated: userInitiated)

        let decision = QueueTransitionDecision(from: before, to: queue)
        #expect(decision.direction == .forward)
        #expect(decision.rowID == rowID)
    }

    @Test func previousRestoresTheDepartingRowToTheFront() throws {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c"]))
        queue.advance()
        let before = queue
        let rowID = try #require(before.current?.id)

        queue.previous()

        let decision = QueueTransitionDecision(from: before, to: queue)
        #expect(decision.direction == .backward)
        #expect(decision.rowID == rowID)
        #expect(queue.continuePlaying.first?.id == rowID)
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying, .autoplay])
    func adjacencyIncludesEveryUpcomingSection(section: PlayQueue.Section) throws {
        var queue = PlayQueue()
        queue.start(tracks(["current"]))
        switch section {
        case .playingNext: queue.playNext(tracks(["next", "tail"]))
        case .continuePlaying: queue.appendToContext(tracks(["next", "tail"]))
        case .autoplay: queue.appendAutoplay(tracks(["next", "tail"]))
        }
        let before = queue
        let rowID = try #require(firstUpcomingID(in: before))

        queue.advance()

        let forward = QueueTransitionDecision(from: before, to: queue)
        #expect(forward.direction == .forward)
        #expect(forward.rowID == rowID)
        let advanced = queue

        queue.previous()

        let backward = QueueTransitionDecision(from: advanced, to: queue)
        #expect(backward.direction == .backward)
        #expect(backward.rowID == rowID)
    }

    @Test func anAutoplayRefillCanAccompanyAnAdvance() throws {
        var queue = PlayQueue()
        queue.start(tracks(["current"]))
        queue.appendAutoplay(tracks(["next"]))
        let before = queue
        let rowID = try #require(before.autoplay.first?.id)

        queue.advance()
        queue.appendAutoplay(tracks(["refill-a", "refill-b", "refill-c"]))

        let decision = QueueTransitionDecision(from: before, to: queue)
        #expect(decision.direction == .forward)
        #expect(decision.rowID == rowID)
    }

    @Test func anEarlierHistoryJumpCrossfades() throws {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c", "d"]))
        queue.advance()
        queue.advance()
        queue.advance()
        let before = queue
        let target = try #require(before.history.first?.id)

        queue.jump(to: target)

        #expect(QueueTransitionDecision(from: before, to: queue) == .crossfade)
    }

    @Test func aFarUpcomingJumpCrossfades() throws {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c", "d"]))
        let before = queue
        let target = try #require(before.continuePlaying.last?.id)

        queue.jump(to: target)

        #expect(QueueTransitionDecision(from: before, to: queue) == .crossfade)
    }

    @Test(arguments: [false, true])
    func shuffleChangesCrossfade(startsShuffled: Bool) {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c"]), shuffle: startsShuffled)
        let before = queue

        queue.setShuffle(!startsShuffled)

        #expect(QueueTransitionDecision(from: before, to: queue) == .crossfade)
    }

    @Test(arguments: [false, true])
    func shuffleChangesCrossfadeAlongsideANewCurrent(startsShuffled: Bool) {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c"]), shuffle: startsShuffled)
        queue.playNext(tracks(["next"]))
        let before = queue

        queue.setShuffle(!startsShuffled)
        queue.advance()

        #expect(queue.current?.id == before.playingNext.first?.id)
        #expect(QueueTransitionDecision(from: before, to: queue) == .crossfade)
    }

    @Test func changingContextCrossfades() {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b"]), context: .init(kind: .album, title: "First"))
        let before = queue

        queue.start(tracks(["c", "d"]), context: .init(kind: .album, title: "Second"))

        #expect(QueueTransitionDecision(from: before, to: queue) == .crossfade)
    }

    @Test func theSameCurrentCrossfades() {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b"]))
        let before = queue

        queue.playNext(tracks(["next"]))

        #expect(QueueTransitionDecision(from: before, to: queue) == .crossfade)
    }

    @Test func restartingBeforeAnAdvanceCrossfades() {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b"]))
        queue.playNext(tracks(["next"]))
        let before = queue

        queue.start(tracks(["replacement"]))
        queue.advance()

        #expect(queue.current?.id == before.playingNext.first?.id)
        #expect(QueueTransitionDecision(from: before, to: queue) == .crossfade)
    }

    @Test func duplicateSongsUseTheirOccurrenceIDs() throws {
        var queue = PlayQueue()
        queue.start(tracks(["same", "same", "same", "same"]))
        let before = queue
        let nextID = try #require(before.continuePlaying.first?.id)

        queue.advance()

        let forward = QueueTransitionDecision(from: before, to: queue)
        #expect(queue.current?.track.id == before.current?.track.id)
        #expect(forward.direction == .forward)
        #expect(forward.rowID == nextID)
        #expect(nextID != before.current?.id)
        let advanced = queue
        let farID = try #require(advanced.continuePlaying.last?.id)

        queue.jump(to: farID)

        #expect(QueueTransitionDecision(from: advanced, to: queue) == .crossfade)
    }

    @Test func backwardRequiresTheFirstRowAcrossAllSections() {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c"]))
        queue.advance()
        queue.playNext(tracks(["listener"]))
        let before = queue

        queue.previous()

        #expect(queue.continuePlaying.first?.id == before.current?.id)
        #expect(queue.playingNext.first?.id != before.current?.id)
        #expect(QueueTransitionDecision(from: before, to: queue) == .crossfade)
    }

    @Test func rapidNavigationUsesTheLatestSnapshots() throws {
        var queue = PlayQueue()
        queue.start(tracks(["a", "b", "c", "d"]))
        let directions: [QueueTransitionDecision.Direction] = [.forward, .forward, .backward, .backward, .forward]

        for direction in directions {
            let before = queue
            let expectedID = try #require(direction == .forward ? firstUpcomingID(in: before) : before.current?.id)
            switch direction {
            case .forward: queue.advance(userInitiated: true)
            case .backward: queue.previous()
            case .crossfade: break
            }

            let decision = QueueTransitionDecision(from: before, to: queue)
            #expect(decision.direction == direction)
            #expect(decision.rowID == expectedID)
        }
    }
}
