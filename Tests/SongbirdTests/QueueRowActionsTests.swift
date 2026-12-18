import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct QueueRowActionsTests {
    private func makeQueue(
        playingNext: [String] = ["next-1", "next-2"], context: [String] = ["context-1", "context-2"]
    ) -> PlayQueue {
        func tracks(_ ids: [String]) -> [PlayableTrack] {
            ids.map { PlayableTrack(id: $0, title: $0, artist: "Juno Reyes") }
        }
        var queue = PlayQueue()
        queue.start(tracks(["current"] + context))
        if !playingNext.isEmpty { queue.playNext(tracks(playingNext)) }
        queue.appendAutoplay(tracks(["autoplay-1"]))
        return queue
    }

    private func rowActions(for entry: QueueEntry, in queue: PlayQueue, isEditable: Bool = true) -> QueueRowActions {
        QueueRowActions(
            entryID: entry.id, isEditable: isEditable,
            playingNext: queue.playingNext.map(\.id), continuePlaying: queue.continuePlaying.map(\.id)
        )
    }

    private func queued(_ trackID: String, in queue: PlayQueue) throws -> QueueEntry {
        try #require(
            (queue.playingNext + queue.continuePlaying + queue.autoplay).first(where: { $0.track.id == trackID }))
    }

    private func upcomingIDs(_ queue: PlayQueue) -> [String] {
        (queue.playingNext + queue.continuePlaying).map(\.track.id)
    }

    @Test func aRowThatCantBeEditedGetsNoSwipes() throws {
        let queue = makeQueue()
        let actions = try rowActions(for: queued("next-2", in: queue), in: queue, isEditable: false)

        #expect(actions == .empty)
        #expect(actions.leadingSwipes.isEmpty)
        #expect(actions.trailingSwipes.isEmpty)
    }

    /// The queue has one action: a song already in the listener's own queue is moved by
    /// dragging, so its only swipe is Remove.
    @Test func aRowInTheListenersQueueGetsOnlyRemove() throws {
        let queue = makeQueue()
        for id in ["next-1", "next-2"] {
            let actions = try rowActions(for: queued(id, in: queue), in: queue)

            #expect(actions.addToQueue == nil)
            #expect(actions.leadingSwipes.isEmpty)
            #expect(actions.trailingSwipes == [.remove])
        }
    }

    @Test func aRowFromTheAlbumCanBeAddedToTheEndOfTheQueue() throws {
        var queue = makeQueue()
        let entry = try queued("context-2", in: queue)
        let actions = rowActions(for: entry, in: queue)

        #expect(actions.leadingSwipes == [.addToQueue])
        #expect(actions.trailingSwipes == [.remove])
        let move = try #require(actions.addToQueue)
        #expect(move == QueueListOrder.Move(entryID: entry.id, section: .playingNext, index: 2))

        queue.move(move.entryID, to: move.section, at: move.index)

        #expect(queue.playingNext.map(\.track.id) == ["next-1", "next-2", "context-2"])
        #expect(queue.continuePlaying.map(\.track.id) == ["context-1"])
        #expect(queue.autoplay.map(\.track.id) == ["autoplay-1"])
    }

    @Test func theFirstSongAddedStartsTheQueue() throws {
        var queue = makeQueue(playingNext: [])
        let entry = try queued("context-1", in: queue)
        let move = try #require(rowActions(for: entry, in: queue).addToQueue)

        #expect(move == QueueListOrder.Move(entryID: entry.id, section: .playingNext, index: 0))
        queue.move(move.entryID, to: move.section, at: move.index)

        #expect(upcomingIDs(queue) == ["context-1", "context-2"])
        #expect(queue.playingNext.map(\.track.id) == ["context-1"])
    }

    @Test func anAutoplayRowCanJoinTheQueue() throws {
        var queue = makeQueue()
        let entry = try queued("autoplay-1", in: queue)
        let actions = rowActions(for: entry, in: queue)

        #expect(actions.leadingSwipes == [.addToQueue])
        let move = try #require(actions.addToQueue)
        queue.move(move.entryID, to: move.section, at: move.index)

        #expect(queue.playingNext.map(\.track.id) == ["next-1", "next-2", "autoplay-1"])
        #expect(queue.autoplay.isEmpty)
    }
}
