import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct PlayQueueMoveTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: "Song \(id)", artist: "Artist")
    }

    @Test func autoplayReorderingRetainsOccurrencesAndClampsIndices() {
        var queue = PlayQueue()
        queue.start([track("current"), track("context")])
        queue.appendAutoplay([track("a"), track("b"), track("c")])
        let original = queue
        let entries = queue.autoplay

        queue.move(entries[2].id, to: .autoplay, at: 0)
        #expect(queue.autoplay == [entries[2], entries[0], entries[1]])
        queue.move(entries[2].id, to: .autoplay, at: 100)
        #expect(queue.autoplay == entries)
        queue.move(entries[1].id, to: .autoplay, at: -100)
        #expect(queue.autoplay == [entries[1], entries[0], entries[2]])
        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.continuePlaying == original.continuePlaying)
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying])
    func autoplayMovesToEitherEarlierSectionAndBack(_ destination: PlayQueue.Section) throws {
        var queue = PlayQueue()
        queue.start([track("current"), track("context")])
        queue.playLast([track("queued")])
        queue.appendAutoplay([track("moved"), track("remaining")])
        let suggestion = try #require(queue.autoplay.first)
        let remaining = queue.autoplay[1]
        let original = queue

        queue.move(suggestion.id, to: destination, at: 1)

        #expect(queue.playingNext == original.playingNext + (destination == .playingNext ? [suggestion] : []))
        #expect(
            queue.continuePlaying == original.continuePlaying + (destination == .continuePlaying ? [suggestion] : []))
        #expect(queue.autoplay == [remaining])
        queue.setAutoplay(false)
        #expect(queue.autoplay.isEmpty)
        #expect((queue.playingNext + queue.continuePlaying).contains(suggestion))
        // Turning Autoplay back on asks for fresh suggestions instead of restoring the old ones.
        queue.setAutoplay(true)
        #expect(queue.autoplay.isEmpty)

        queue.move(suggestion.id, to: .autoplay, at: 0)

        #expect(queue.playingNext == original.playingNext)
        #expect(queue.continuePlaying == original.continuePlaying)
        #expect(queue.autoplay == [suggestion])
        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(suggestion.origin == .autoplay)
    }

    @Test func listenerAndContextOccurrencesCanMoveThroughEverySection() throws {
        var queue = PlayQueue()
        queue.start([track("current"), track("context")])
        queue.playLast([track("queued")])
        queue.appendAutoplay([track("similar")])
        let context = try #require(queue.continuePlaying.first)
        let listener = try #require(queue.playingNext.first)
        let similar = try #require(queue.autoplay.first)
        let current = queue.current

        queue.move(listener.id, to: .autoplay, at: 100)
        queue.move(context.id, to: .autoplay, at: -1)
        #expect(queue.playingNext.isEmpty)
        #expect(queue.continuePlaying.isEmpty)
        #expect(queue.autoplay == [context, similar, listener])

        queue.move(listener.id, to: .continuePlaying, at: 0)
        queue.move(context.id, to: .playingNext, at: 0)
        #expect(queue.playingNext == [context])
        #expect(queue.continuePlaying == [listener])
        #expect(queue.autoplay == [similar])
        #expect(queue.current == current)
        #expect(context.origin == .context)
        #expect(listener.origin == .user)
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying])
    func previousAndForwardRetainTheMovedAutoplayOccurrence(_ destination: PlayQueue.Section) throws {
        var queue = PlayQueue()
        queue.start([track("context")])
        let context = try #require(queue.current)
        queue.appendAutoplay([track("moved"), track("remaining")])
        let suggestion = try #require(queue.autoplay.first)
        let remaining = queue.autoplay[1]
        queue.move(suggestion.id, to: destination, at: 0)
        let advanced = queue.advance()
        #expect(advanced == suggestion.track)
        #expect(queue.current == suggestion)
        #expect(queue.playingNext.isEmpty)
        #expect(queue.continuePlaying.isEmpty)

        for _ in 0..<2 {
            let previous = queue.previous()
            #expect(previous == context.track)
            #expect(queue.current == context)
            #expect(queue.playingNext == (destination == .playingNext ? [suggestion] : []))
            #expect(queue.continuePlaying == (destination == .continuePlaying ? [suggestion] : []))
            #expect(queue.autoplay == [remaining])
            let forward = queue.advance()
            #expect(forward == suggestion.track)
            #expect(queue.current == suggestion)
            #expect(queue.current?.origin == .autoplay)
        }
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying, .autoplay])
    func previousUsesTheLastChosenDestination(_ destination: PlayQueue.Section) throws {
        var queue = PlayQueue()
        queue.start([track("context")])
        let context = try #require(queue.current)
        queue.appendAutoplay([track("moved")])
        let suggestion = try #require(queue.autoplay.first)
        queue.move(suggestion.id, to: .playingNext, at: 0)
        queue.move(suggestion.id, to: .continuePlaying, at: 0)
        queue.move(suggestion.id, to: .autoplay, at: 0)
        queue.move(suggestion.id, to: destination, at: 0)
        queue.advance()

        let previous = queue.previous()

        #expect(previous == context.track)
        #expect(queue.playingNext == (destination == .playingNext ? [suggestion] : []))
        #expect(queue.continuePlaying == (destination == .continuePlaying ? [suggestion] : []))
        #expect(queue.autoplay == (destination == .autoplay ? [suggestion] : []))
        let forward = queue.advance()
        #expect(forward == suggestion.track)
        #expect(queue.current == suggestion)
    }

    @Test func previousReturnsListenerAndContextOccurrencesMovedToAutoplay() throws {
        var queue = PlayQueue()
        queue.start([track("current"), track("context")])
        let originalCurrent = try #require(queue.current)
        let context = try #require(queue.continuePlaying.first)
        queue.playLast([track("queued")])
        let listener = try #require(queue.playingNext.first)
        queue.move(context.id, to: .autoplay, at: 0)
        queue.move(listener.id, to: .autoplay, at: 0)
        #expect(queue.autoplay == [listener, context])
        queue.advance()

        let firstPrevious = queue.previous()

        #expect(firstPrevious == originalCurrent.track)
        #expect(queue.autoplay == [listener, context])
        #expect(queue.playingNext.isEmpty)
        #expect(queue.continuePlaying.isEmpty)
        queue.advance()
        queue.advance()
        #expect(queue.current == context)
        let secondPrevious = queue.previous()
        #expect(secondPrevious == listener.track)
        #expect(queue.current == listener)
        #expect(queue.autoplay == [context])
        let forward = queue.advance()
        #expect(forward == context.track)
        #expect(queue.current == context)
    }

    @Test func jumpingBackRestoresMovedOccurrencesInTheirChosenSections() throws {
        var queue = PlayQueue()
        queue.start([track("current"), track("context")])
        queue.appendAutoplay([track("a"), track("b"), track("c")])
        let a = queue.autoplay[0]
        let b = queue.autoplay[1]
        let c = queue.autoplay[2]
        queue.move(a.id, to: .continuePlaying, at: 0)
        queue.move(b.id, to: .playingNext, at: 0)
        let original = queue
        let current = try #require(queue.current)
        queue.jump(to: c.id)

        queue.jump(to: current.id)

        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.continuePlaying == original.continuePlaying)
        #expect(queue.autoplay == original.autoplay)
        for entry in original.playingNext + original.continuePlaying + original.autoplay {
            let next = queue.advance()
            #expect(next == entry.track)
            #expect(queue.current == entry)
        }
    }

    @Test func movedAutoplayStaysInContinuePlayingWhenShuffleChanges() throws {
        var queue = PlayQueue()
        queue.start([track("current"), track("one"), track("two"), track("three")])
        queue.appendAutoplay([track("moved"), track("remaining")])
        let suggestion = try #require(queue.autoplay.first)
        queue.move(suggestion.id, to: .continuePlaying, at: 1)
        let upcomingIDs = Set(queue.continuePlaying.map(\.id))
        let autoplay = queue.autoplay
        var generator = QueueMoveGenerator(seed: 43)

        queue.setShuffle(true, using: &generator)
        #expect(Set(queue.continuePlaying.map(\.id)) == upcomingIDs)
        #expect(queue.continuePlaying.contains(suggestion))
        #expect(queue.autoplay == autoplay)
        queue.setShuffle(false, using: &generator)
        #expect(Set(queue.continuePlaying.map(\.id)) == upcomingIDs)
        #expect(queue.continuePlaying.contains(suggestion))
        #expect(queue.autoplay == autoplay)

        queue.jump(to: suggestion.id)
        let previous = queue.previous()
        #expect(previous != nil)
        #expect(queue.continuePlaying.first == suggestion)
        #expect(queue.playingNext.isEmpty)
        let forward = queue.advance()
        #expect(forward == suggestion.track)
        #expect(queue.current == suggestion)
    }

    @Test func previousAndForwardKeepMovedIdentityAfterTheQueueEnds() throws {
        var queue = PlayQueue()
        queue.start([track("context")])
        let context = try #require(queue.current)
        queue.appendAutoplay([track("moved")])
        let suggestion = try #require(queue.autoplay.first)
        queue.move(suggestion.id, to: .continuePlaying, at: 0)
        queue.advance()
        let ended = queue.advance()
        #expect(ended == nil)
        #expect(queue.current == nil)

        let last = queue.previous()
        #expect(last == suggestion.track)
        #expect(queue.current == suggestion)
        let previous = queue.previous()
        #expect(previous == context.track)
        #expect(queue.continuePlaying == [suggestion])
        #expect(queue.playingNext.isEmpty)
        #expect(queue.autoplay.isEmpty)
        let forward = queue.advance()
        #expect(forward == suggestion.track)
        #expect(queue.current == suggestion)
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying])
    func previousAndNaturalAdvanceKeepTheShuffledQueueAndMovedIdentity(_ destination: PlayQueue.Section) throws {
        var queue = PlayQueue()
        var generator = QueueMoveGenerator(seed: 71)
        queue.start((0..<6).map { track("context-\($0)") }, at: 0, shuffle: true, using: &generator)
        queue.appendAutoplay([track("moved"), track("remaining")])
        let suggestion = try #require(queue.autoplay.first)
        queue.move(suggestion.id, to: destination, at: 0)
        let before = queue
        queue.advance(userInitiated: true)
        #expect(queue.current == suggestion)

        let previous = queue.previous()

        #expect(previous == before.current?.track)
        #expect(queue == before)
        #expect(queue.isShuffled)
        let next = queue.advance()
        #expect(next == suggestion.track)
        #expect(queue.current == suggestion)
        #expect(queue.isShuffled)
        let entries = queue.history + [suggestion] + queue.playingNext + queue.continuePlaying + queue.autoplay
        #expect(Set(entries.map(\.id)).count == entries.count)
    }

    @Test func removingSuggestionsFromEverySectionAllowsRefillWithFreshOccurrences() throws {
        var queue = PlayQueue()
        queue.start([track("current")])
        let current = queue.current
        queue.appendAutoplay([track("a"), track("b"), track("c")])
        let suggestions = queue.autoplay
        queue.move(suggestions[0].id, to: .playingNext, at: 0)
        queue.move(suggestions[1].id, to: .continuePlaying, at: 0)
        #expect(!queue.needsAutoplay)

        queue.remove(Set(suggestions.map(\.id)))

        #expect(queue.current == current)
        #expect(queue.upcomingCount == 0)
        #expect(queue.needsAutoplay)
        #expect(try !hasDestinations(queue))
        queue.appendAutoplay(suggestions.map(\.track))
        #expect(queue.autoplay.map(\.track) == suggestions.map(\.track))
        #expect(Set(queue.autoplay.map(\.id)).isDisjoint(with: Set(suggestions.map(\.id))))
    }

    @Test func refillExcludesCurrentAndMovedSongsInEveryUpcomingSection() {
        var queue = PlayQueue()
        queue.start([track("current"), track("context")])
        queue.playLast([track("queued")])
        queue.appendAutoplay([track("a"), track("b"), track("c")])
        let suggestions = queue.autoplay
        queue.move(suggestions[0].id, to: .playingNext, at: 0)
        queue.move(suggestions[1].id, to: .continuePlaying, at: 0)

        queue.appendAutoplay(["current", "context", "queued", "a", "b", "c", "fresh", "fresh"].map(track))

        #expect(queue.autoplay.map(\.track.id) == ["c", "fresh"])
        queue.advance()
        #expect(queue.current == suggestions[0])
        queue.appendAutoplay([track("a"), track("fresh"), track("new")])
        #expect(queue.autoplay.map(\.track.id) == ["c", "fresh", "new"])
        #expect(queue.current == suggestions[0])
    }

    @Test func clearingSectionsAndStartingContextDiscardObsoleteDestinations() throws {
        var queue = PlayQueue()
        queue.start([track("current")])
        queue.appendAutoplay([track("a"), track("b"), track("c")])
        let suggestions = queue.autoplay
        queue.move(suggestions[0].id, to: .playingNext, at: 0)
        queue.clearPlayingNext()
        #expect(try !hasDestinations(queue))
        queue.move(suggestions[1].id, to: .autoplay, at: 0)
        queue.clearAutoplay()
        #expect(try !hasDestinations(queue))

        queue.appendAutoplay([track("moved")])
        let moved = try #require(queue.autoplay.first)
        queue.move(moved.id, to: .continuePlaying, at: 0)
        queue.start([track("replacement")])
        #expect(try !hasDestinations(queue))
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying, .autoplay])
    func adjacentTransitionsNameTheSameOccurrenceInBothDirections(_ destination: PlayQueue.Section) throws {
        var queue = PlayQueue()
        queue.start([track("current")])
        queue.appendAutoplay([track("moved"), track("remaining")])
        let suggestion = try #require(queue.autoplay.first)
        queue.move(suggestion.id, to: destination, at: 0)
        let before = queue
        queue.advance()
        let forward: PlayQueue.Transition = .forward(entryID: suggestion.id, section: destination)
        #expect(before.transition(to: queue) == forward)
        let advanced = queue

        queue.previous()

        let backward: PlayQueue.Transition = .backward(entryID: suggestion.id, section: destination)
        #expect(advanced.transition(to: queue) == backward)
        #expect(queue == before)
    }

    @Test func transitionsDistinguishRepeatedSongOccurrences() throws {
        var queue = PlayQueue()
        queue.start([track("same"), track("same"), track("same")])
        let before = queue
        let upcoming = try #require(queue.continuePlaying.first)
        queue.advance()

        let forward: PlayQueue.Transition = .forward(entryID: upcoming.id, section: .continuePlaying)
        #expect(before.transition(to: queue) == forward)
        #expect(before.current?.track == queue.current?.track)
        #expect(before.current?.id != queue.current?.id)
        let advanced = queue
        queue.previous()
        let backward: PlayQueue.Transition = .backward(entryID: upcoming.id, section: .continuePlaying)
        #expect(advanced.transition(to: queue) == backward)
    }

    @Test func unchangedEntriesAndDistantJumpsHaveNoAdjacentTransition() throws {
        var queue = PlayQueue()
        queue.start((0..<5).map { track("context-\($0)") })
        let original = queue
        let originalCurrent = try #require(queue.current)
        var generator = QueueMoveGenerator(seed: 97)
        queue.setShuffle(true, using: &generator)
        #expect(original.transition(to: queue) == nil)
        queue = original
        let distant = queue.continuePlaying[2]
        queue.jump(to: distant.id)
        #expect(original.transition(to: queue) == nil)
        let jumped = queue
        queue.jump(to: originalCurrent.id)
        #expect(jumped.transition(to: queue) == nil)
    }

    @Test func repeatOneAndQueueCompletionHaveNoAdjacentTransition() {
        var queue = PlayQueue()
        queue.start([track("current")])
        queue.setRepeat(.one)
        let repeating = queue
        queue.advance()
        #expect(repeating.transition(to: queue) == nil)
        queue.setRepeat(.off)
        let last = queue
        queue.advance()
        #expect(last.transition(to: queue) == nil)
    }

    @Test func historyEvictionDiscardsTheMovedOccurrencesDestination() throws {
        var queue = PlayQueue()
        queue.start([track("context")])
        queue.appendAutoplay([track("moved")])
        let suggestion = try #require(queue.autoplay.first)
        queue.move(suggestion.id, to: .playingNext, at: 0)
        queue.advance()
        queue.appendToContext((0..<201).map { track("context-\($0)") })

        for _ in 0..<201 { queue.advance() }

        #expect(queue.history.count == 200)
        #expect(!queue.history.contains(suggestion))
        #expect(try !hasDestinations(queue))
    }

    private func hasDestinations(_ queue: PlayQueue) throws -> Bool {
        let data = try JSONEncoder().encode(queue)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return fields["explicitDestinations"] != nil
    }
}

private struct QueueMoveGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
