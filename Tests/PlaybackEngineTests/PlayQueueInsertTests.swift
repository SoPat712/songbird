import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct PlayQueueInsertTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: "Song \(id)", artist: "Artist", album: "Paper Moons")
    }

    private func songs(_ count: Int) -> [PlayableTrack] {
        (0..<count).map { track(String($0)) }
    }

    @Test func unshuffledInsertionKeepsCanonicalRemainderAndManualEntries() throws {
        let tracks = songs(12)
        let context = QueueContext(kind: .playlist, id: "paged", title: "Paper Moons")
        var queue = PlayQueue()
        queue.start([track("earlier")])
        queue.start([tracks[4], tracks[5], tracks[8], tracks[9]], at: 1, context: context)
        queue.playLast([track("queued"), track("moved")])
        let moved = try #require(queue.playingNext.last)
        queue.move(moved.id, to: .continuePlaying, at: 0)
        let movedContext = try #require(queue.continuePlaying.last)
        queue.move(movedContext.id, to: .playingNext, at: 1)
        queue.appendAutoplay([track("similar")])
        let original = queue

        queue.insertIntoContext(Array(tracks.prefix(4)), atContextIndex: 0)
        #expect(queue.continuePlaying == original.continuePlaying)
        queue.insertIntoContext(Array(tracks[6..<8]), atContextIndex: 6)
        queue.insertIntoContext(Array(tracks[10..<12]), atContextIndex: 10)

        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.autoplay == original.autoplay)
        #expect(queue.context == context)
        #expect(queue.continuePlaying.first == moved)
        #expect(queue.continuePlaying.map(\.track) == [moved.track] + Array(tracks[6..<9]) + Array(tracks[10..<12]))
        #expect(queue.playingNext.last == movedContext)
    }

    @Test func shuffledInsertionRetainsEveryOccurrenceIncludingDuplicateSongIDs() throws {
        let duplicate = track("duplicate")
        let initial = [track("middle"), duplicate, duplicate, track("later")]
        let prefix = [duplicate, track("earlier"), duplicate]
        let interior = [duplicate, track("between")]
        var queue = PlayQueue()
        var generator = ContextInsertGenerator(seed: 307)
        queue.start([track("history")])
        queue.start(initial, at: 1, shuffle: true, using: &generator)
        queue.playLast([track("queued")])
        queue.appendAutoplay([track("similar")])
        let original = queue
        let originalIDs = Set(original.continuePlaying.map(\.id))
        var repeated = queue
        var repeatedGenerator = generator

        queue.insertIntoContext(prefix, atContextIndex: 0, using: &generator)
        queue.insertIntoContext(interior, atContextIndex: 5, using: &generator)
        repeated.insertIntoContext(prefix, atContextIndex: 0, using: &repeatedGenerator)
        repeated.insertIntoContext(interior, atContextIndex: 5, using: &repeatedGenerator)

        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.autoplay == original.autoplay)
        #expect(queue.continuePlaying.filter { originalIDs.contains($0.id) } == original.continuePlaying)
        #expect(queue.continuePlaying.map(\.track) == repeated.continuePlaying.map(\.track))
        let entries = [try #require(queue.current)] + queue.continuePlaying
        let expected = initial + prefix + interior
        #expect(entries.count == expected.count)
        #expect(entries.map(\.track.id).sorted() == expected.map(\.id).sorted())
        #expect(Set(entries.map(\.id)).count == entries.count)
        #expect(entries.allSatisfy { $0.origin == .context })

        var repeatQueue = queue
        repeatQueue.clearPlayingNext()
        repeatQueue.clearAutoplay()
        let cycle = try nextRepeatCycle(repeatQueue, using: generator)
        #expect(cycle.map(\.track.id).sorted() == expected.map(\.id).sorted())
        #expect(Set(cycle.map(\.id)).count == expected.count)
        #expect(Set(cycle.map(\.id)).isDisjoint(with: Set(entries.map(\.id))))
    }

    @Test(arguments: [false, true])
    func unshuffleAfterEarlierPagesArriveUsesTheLatestContextAnchor(_ userSongIsCurrent: Bool) throws {
        let tracks = songs(12)
        var queue = PlayQueue()
        var generator = ContextInsertGenerator(seed: 331)
        queue.start(Array(tracks[4..<8]), at: 1, shuffle: true, using: &generator)
        if userSongIsCurrent {
            queue.playNext([track("current-user")])
            queue.advance(using: &generator)
        }
        queue.playLast([track("queued")])
        queue.appendAutoplay([track("similar")])
        let original = queue

        queue.insertIntoContext(Array(tracks.prefix(4)), atContextIndex: 0, using: &generator)
        queue.insertIntoContext(Array(tracks[8..<12]), atContextIndex: 8, using: &generator)
        let laterIDs = Set(queue.continuePlaying.filter { tracks[6..<12].contains($0.track) }.map(\.id))
        queue.setShuffle(false, using: &generator)

        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.autoplay == original.autoplay)
        #expect(queue.continuePlaying.map(\.track) == Array(tracks[6..<12]))
        #expect(Set(queue.continuePlaying.map(\.id)) == laterIDs)
    }

    @Test(arguments: [false, true])
    func insertedPagesRepeatWithCanonicalIndicesAfterRestoration(_ shuffle: Bool) throws {
        let tracks = songs(12)
        var queue = PlayQueue()
        var generator = ContextInsertGenerator(seed: 353)
        queue.start([tracks[4], tracks[5], tracks[8], tracks[9]], at: 1, shuffle: shuffle, using: &generator)
        queue.insertIntoContext(Array(tracks.prefix(4)), atContextIndex: 0, using: &generator)
        queue.insertIntoContext(Array(tracks[6..<8]), atContextIndex: 6, using: &generator)
        queue.insertIntoContext(Array(tracks[10..<12]), atContextIndex: 10, using: &generator)
        let data = try JSONEncoder().encode(queue)
        let restored = try JSONDecoder().decode(PlayQueue.self, from: data)
        #expect(restored == queue)

        let cycle = try nextRepeatCycle(restored, using: generator)

        #expect(cycle.count == tracks.count)
        #expect(cycle.map(\.track.id).sorted() == tracks.map(\.id).sorted())
        #expect(Set(cycle.map(\.id)).count == cycle.count)
        if !shuffle { #expect(cycle.map(\.track) == tracks) }
        let currentPass = [try #require(queue.current)] + queue.continuePlaying
        #expect(Set(cycle.map(\.id)).isDisjoint(with: Set(currentPass.map(\.id))))
    }

    @Test func shuffledInsertionPreservesTheRetainedRepeatPermutation() throws {
        let tracks = songs(12)
        var queue = PlayQueue()
        var generator = ContextInsertGenerator(seed: 379)
        queue.start([tracks[4], tracks[5], tracks[8], tracks[9]], at: 1, shuffle: true, using: &generator)
        var previousOrder = try nextRepeatCycle(queue, using: generator).map(\.track)
        let pages = [
            (tracks: Array(tracks.prefix(4)), index: 0),
            (tracks: Array(tracks[6..<8]), index: 6),
            (tracks: Array(tracks[10..<12]), index: 10),
        ]

        for page in pages {
            let previousTracks = Set(previousOrder)
            queue.insertIntoContext(page.tracks, atContextIndex: page.index, using: &generator)
            let order = try nextRepeatCycle(queue, using: generator).map(\.track)

            #expect(order.filter { previousTracks.contains($0) } == previousOrder)
            #expect(order.count == previousOrder.count + page.tracks.count)
            #expect(Set(order) == previousTracks.union(page.tracks))
            previousOrder = order
        }
    }

    @Test(arguments: [false, true])
    func invalidAndEmptyInsertionsLeaveTheQueueAndRandomnessUnchanged(_ shuffle: Bool) {
        var queue = PlayQueue()
        var generator = ContextInsertGenerator(seed: 397)
        queue.start(songs(3), at: 1, shuffle: shuffle, using: &generator)
        queue.playLast([track("queued")])
        queue.appendAutoplay([track("similar")])
        queue.setRepeat(.all)
        let original = queue
        let calls = generator.calls

        queue.insertIntoContext([track("invalid")], atContextIndex: -1, using: &generator)
        queue.insertIntoContext([track("invalid")], atContextIndex: 4, using: &generator)
        queue.insertIntoContext([track("invalid")], atContextIndex: Int.max, using: &generator)
        queue.insertIntoContext([], atContextIndex: 1, using: &generator)
        queue.insertIntoContext([], atContextIndex: 3, using: &generator)

        #expect(queue == original)
        #expect(generator.calls == calls)
    }

    @Test(arguments: [false, true])
    func insertionAtTheContextEndMatchesAppend(_ shuffle: Bool) throws {
        var inserted = PlayQueue()
        var generator = ContextInsertGenerator(seed: 419)
        inserted.start(songs(4), at: 1, shuffle: shuffle, using: &generator)
        var appended = inserted
        var appendGenerator = generator
        let additions = [track("four"), track("five")]

        inserted.insertIntoContext(additions, atContextIndex: 4, using: &generator)
        appended.appendToContext(additions, using: &appendGenerator)

        #expect(inserted.current == appended.current)
        #expect(inserted.history == appended.history)
        #expect(inserted.continuePlaying.map(\.track) == appended.continuePlaying.map(\.track))
        #expect(generator.calls == appendGenerator.calls)
        let insertedCycle = try nextRepeatCycle(inserted, using: generator)
        let appendedCycle = try nextRepeatCycle(appended, using: appendGenerator)
        #expect(insertedCycle.map(\.track) == appendedCycle.map(\.track))
    }

    private func nextRepeatCycle(_ queue: PlayQueue, using generator: ContextInsertGenerator) throws -> [QueueEntry] {
        var queue = queue
        var generator = generator
        queue.setRepeat(.all)
        if let last = queue.continuePlaying.last { queue.jump(to: last.id) }
        #expect(queue.upcomingCount == 0)
        let next = try #require(queue.peekNext())
        #expect(queue.advance(using: &generator) == next)
        return [try #require(queue.current)] + queue.continuePlaying
    }
}

private struct ContextInsertGenerator: RandomNumberGenerator {
    private var state: UInt64
    private(set) var calls = 0

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        calls += 1
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
