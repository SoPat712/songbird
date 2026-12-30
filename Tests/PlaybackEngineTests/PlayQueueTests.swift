import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct PlayQueueTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: "Song \(id)", artist: "Artist", album: "Paper Moons")
    }

    private func songs(_ count: Int) -> [PlayableTrack] {
        (0..<count).map { track(String($0 + 1)) }
    }

    @Test func emptyQueueDefaultsAndNavigation() {
        var queue = PlayQueue()
        let original = queue
        #expect(queue.current == nil)
        #expect(queue.history.isEmpty)
        #expect(queue.playingNext.isEmpty)
        #expect(queue.continuePlaying.isEmpty)
        #expect(queue.autoplay.isEmpty)
        #expect(queue.context == nil)
        #expect(!queue.isShuffled)
        #expect(queue.repeatMode == .off)
        #expect(queue.isAutoplayOn)
        #expect(queue.needsAutoplay)
        #expect(queue.upcomingCount == 0)
        #expect(queue.earlierCount == 0)
        #expect(queue.peekNext() == nil)
        #expect(queue.previous() == nil)
        #expect(queue.advance() == nil)
        #expect(queue == original)
    }

    @Test func upcomingSongsFollowThePlayOrderWithoutChangingTheQueue() throws {
        var queue = PlayQueue()
        let tracks = songs(3)
        queue.start(
            tracks, at: 0, context: QueueContext(kind: .album, id: "album", title: "Paper Moons"), shuffle: false)
        queue.playNext([track("next")])
        let before = queue

        #expect(queue.peekUpcoming(2) == [track("next"), tracks[1]])
        #expect(queue.peekUpcoming(9) == [track("next"), tracks[1], tracks[2]])
        #expect(queue.peekUpcoming(0).isEmpty)
        #expect(queue == before)
        // Repeat-all goes round to the start of the next cycle; repeat-one plays the same song again.
        queue.setRepeat(.all)
        #expect(queue.peekUpcoming(5).prefix(4) == [track("next"), tracks[1], tracks[2], tracks[0]])
        queue.setRepeat(.one)
        #expect(queue.peekUpcoming(2).isEmpty)
    }

    @Test func startAtIndexPreservesHistoryAndPlayingNext() throws {
        var queue = PlayQueue()
        queue.start([track("old")])
        let old = try #require(queue.current)
        queue.playLast([track("queued")])
        let playingNext = queue.playingNext
        queue.appendAutoplay([track("similar")])
        let tracks = songs(10)
        let context = QueueContext(kind: .album, id: "album", title: "Paper Moons")

        queue.start(tracks, at: 3, context: context, shuffle: false)

        #expect(queue.current?.track == tracks[3])
        #expect(queue.current?.origin == .context)
        #expect(queue.continuePlaying.map(\.track) == Array(tracks[4...]))
        #expect(queue.continuePlaying.allSatisfy { $0.origin == .context })
        #expect(queue.history == [old])
        #expect(queue.playingNext == playingNext)
        #expect(queue.autoplay.isEmpty)
        #expect(queue.context == context)
        #expect(queue.upcomingCount == 7)
        #expect(queue.earlierCount == 1)
    }

    @Test func startWithoutIndexAndSeededShuffle() throws {
        let tracks = songs(10)
        var queue = PlayQueue()
        queue.start(tracks)
        #expect(queue.current?.track == tracks[0])
        #expect(queue.continuePlaying.map(\.track) == Array(tracks.dropFirst()))

        var generator = SeededGenerator(seed: 41)
        var expectedGenerator = SeededGenerator(seed: 41)
        let selected = try #require(tracks.indices.randomElement(using: &expectedGenerator))
        var expected = tracks.enumerated().compactMap { index, track in index == selected ? nil : track }
        expected.shuffle(using: &expectedGenerator)
        queue.start(tracks, shuffle: true, using: &generator)

        #expect(queue.current?.track == tracks[selected])
        #expect(queue.continuePlaying.map(\.track) == expected)
        #expect(queue.history.map(\.track) == [tracks[0]])
        #expect(queue.isShuffled)
    }

    @Test func shuffledStartAtExplicitIndexIncludesEveryOtherOccurrence() throws {
        let tracks = songs(10)
        var queue = PlayQueue()
        var generator = SeededGenerator(seed: 19)
        var expectedGenerator = SeededGenerator(seed: 19)
        var expected = tracks.enumerated().compactMap { index, track in index == 3 ? nil : track }
        expected.shuffle(using: &expectedGenerator)

        queue.start(tracks, at: 3, shuffle: true, using: &generator)

        #expect(queue.current?.track == tracks[3])
        #expect(queue.continuePlaying.map(\.track) == expected)
        let entries = [try #require(queue.current)] + queue.continuePlaying
        #expect(Set(entries.map(\.id)).count == tracks.count)
        #expect(Set(entries.map(\.track)) == Set(tracks))
    }

    @Test func invalidStartIsUnchangedAndEmptyStartClearsContextPlayback() throws {
        var queue = PlayQueue()
        queue.start(songs(3))
        queue.playNext([track("queued")])
        queue.appendAutoplay([track("similar")])
        let original = queue
        queue.start(songs(2), at: -1)
        #expect(queue == original)
        queue.start(songs(2), at: 2)
        #expect(queue == original)

        queue.start([])
        #expect(queue.current == nil)
        #expect(queue.history == [try #require(original.current)])
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.continuePlaying.isEmpty)
        #expect(queue.autoplay.isEmpty)
        #expect(queue.context == nil)
        queue.setRepeat(.all)
        #expect(queue.peekNext() == track("queued"))
        #expect(queue.advance() == track("queued"))
        #expect(queue.advance() == nil)
    }

    @Test func playNextPrependsAndPlayLastAppendsInSuppliedOrder() {
        var queue = PlayQueue()
        queue.start([track("current")])
        queue.playNext([track("a"), track("b")])
        queue.playNext([track("c")])
        queue.playLast([track("d")])

        #expect(queue.current?.track == track("current"))
        #expect(queue.playingNext.map(\.track.id) == ["c", "a", "b", "d"])
        #expect(queue.playingNext.allSatisfy { $0.origin == .user })
    }

    @Test func contextAppendKeepsListenerAndAutoplaySectionsAndSuppliedOrder() throws {
        var queue = PlayQueue()
        let context = QueueContext(kind: .songs, title: "Songs")
        queue.start(songs(3), context: context)
        queue.advance()
        queue.playLast([track("queued")])
        queue.appendAutoplay([track("similar")])
        let original = queue
        let additions = [track("four"), track("five")]

        queue.appendToContext(additions)

        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.context == context)
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.autoplay == original.autoplay)
        #expect(queue.continuePlaying.map(\.track) == original.continuePlaying.map(\.track) + additions)
        #expect(queue.continuePlaying.allSatisfy { $0.origin == .context })
        #expect(queue.advance() == track("queued"))
        #expect(queue.advance() == track("3"))
        #expect(queue.advance() == additions[0])
        #expect(queue.previous() == track("3"))
        #expect(queue.continuePlaying.map(\.track) == additions)
        #expect(try #require(queue.continuePlaying.first).origin == .context)
    }

    @Test func shuffledContextAppendInsertsOnlyAmongUpcomingEntriesAndRestoresContextOrder() throws {
        var queue = PlayQueue()
        queue.start([track("earlier")])
        let tracks = songs(8)
        var generator = SeededGenerator(seed: 37)
        queue.start(tracks, at: 0, shuffle: true, using: &generator)
        queue.playNext([track("queued")])
        let original = queue
        let additions = [track("nine"), track("ten"), track("eleven")]
        var repeated = queue
        var repeatedGenerator = generator

        queue.appendToContext(additions, using: &generator)
        repeated.appendToContext(additions, using: &repeatedGenerator)

        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.continuePlaying.map(\.track) == repeated.continuePlaying.map(\.track))
        let originalIDs = Set(original.continuePlaying.map(\.id))
        #expect(queue.continuePlaying.filter { originalIDs.contains($0.id) } == original.continuePlaying)
        let upcoming = queue.continuePlaying
        #expect(Set(upcoming.map(\.track)) == Set(original.continuePlaying.map(\.track) + additions))
        #expect(Set(upcoming.map(\.id)).count == upcoming.count)

        queue.setShuffle(false)
        #expect(queue.continuePlaying.map(\.track) == Array(tracks.dropFirst()) + additions)
        #expect(Set(queue.continuePlaying.map(\.id)) == Set(upcoming.map(\.id)))
    }

    @Test func contextAppendParticipatesInRepeatAndQueueRestoration() throws {
        var queue = PlayQueue()
        let first = track("first")
        let duplicate = track("duplicate")
        queue.start([first])
        queue.setRepeat(.all)
        queue.appendToContext([duplicate, duplicate])
        let appended = queue.continuePlaying
        #expect(appended[0].id != appended[1].id)
        let data = try JSONEncoder().encode(queue)
        var restored = try JSONDecoder().decode(PlayQueue.self, from: data)
        #expect(restored == queue)
        #expect(restored.advance() == duplicate)
        #expect(restored.advance() == duplicate)
        #expect(restored.peekNext() == first)
        #expect(restored.advance() == first)
        #expect(restored.continuePlaying.map(\.track) == [duplicate, duplicate])
        #expect(Set(restored.continuePlaying.map(\.id)).isDisjoint(with: Set(appended.map(\.id))))
    }

    @Test func emptyContextAppendLeavesQueueAndShuffledRepeatUnchanged() {
        var queue = PlayQueue()
        var generator = SeededGenerator(seed: 67)
        queue.start(songs(4), shuffle: true, using: &generator)
        queue.setRepeat(.all)
        let original = queue
        queue.appendToContext([], using: &generator)
        #expect(queue == original)
    }

    @Test func listenerAdditionsStartTheirFirstSongWhenIdle() {
        var next = PlayQueue()
        next.playNext([track("a"), track("b")])
        #expect(next.current?.track == track("a"))
        #expect(next.current?.origin == .user)
        #expect(next.playingNext.map(\.track.id) == ["b"])

        var last = PlayQueue()
        last.playLast([track("c"), track("d")])
        #expect(last.current?.track == track("c"))
        #expect(last.current?.origin == .user)
        #expect(last.playingNext.map(\.track.id) == ["d"])

        // Starting an empty context preserves an existing listener backlog.
        last.start([])
        last.playLast([track("e"), track("f")])
        #expect(last.current?.track == track("e"))
        #expect(last.playingNext.map(\.track.id) == ["d", "f"])

        let unchanged = last
        last.playNext([])
        last.playLast([])
        #expect(last == unchanged)
    }

    @Test func advanceAndPeekFollowSectionPriority() {
        var queue = PlayQueue()
        let tracks = songs(3)
        queue.start(tracks)
        queue.playNext([track("a"), track("b")])
        queue.appendAutoplay([track("x"), track("y")])
        let expected = [track("a"), track("b"), tracks[1], tracks[2], track("x"), track("y")]

        for next in expected {
            let beforePeek = queue
            #expect(queue.peekNext() == next)
            #expect(queue == beforePeek)
            #expect(queue.advance() == next)
        }
        #expect(queue.peekNext() == nil)
        #expect(queue.advance() == nil)
        #expect(queue.current == nil)
        #expect(queue.history.map(\.track) == [tracks[0]] + expected)
        #expect(queue.upcomingCount == 0)
        #expect(queue.earlierCount == 7)
    }

    @Test func historyDropsItsOldestEntriesAboveTwoHundred() {
        var queue = PlayQueue()
        let tracks = songs(205)
        queue.start(tracks)
        for _ in tracks { queue.advance() }

        #expect(queue.current == nil)
        #expect(queue.history.map(\.track) == Array(tracks.suffix(200)))
        #expect(queue.earlierCount == 200)
        #expect(Set(queue.history.map(\.id)).count == 200)
    }

    @Test func repeatOneRepeatsAutomaticEndsButAllowsUserSkips() {
        let tracks = songs(2)
        var queue = PlayQueue()
        queue.start(tracks)
        queue.setRepeat(.one)
        let repeating = queue

        #expect(queue.peekNext() == tracks[0])
        #expect(queue.advance() == tracks[0])
        #expect(queue == repeating)
        #expect(queue.advance(userInitiated: true) == tracks[1])
        #expect(queue.history.map(\.track) == [tracks[0]])
        #expect(queue.peekNext() == tracks[1])
        #expect(queue.advance() == tracks[1])
        #expect(queue.advance(userInitiated: true) == nil)
        #expect(queue.peekNext() == nil)
    }

    @Test func repeatAllRestartsOriginalContextAfterEveryUpcomingSection() throws {
        let tracks = songs(3)
        var queue = PlayQueue()
        queue.start(tracks, at: 1)
        let initial = try #require(queue.current)
        queue.playNext([track("queued")])
        queue.appendAutoplay([track("similar")])
        queue.setRepeat(.all)

        #expect(queue.advance() == track("queued"))
        #expect(queue.advance() == tracks[2])
        #expect(queue.advance() == track("similar"))
        #expect(queue.peekNext() == tracks[0])
        #expect(queue.advance() == tracks[0])
        #expect(queue.continuePlaying.map(\.track) == Array(tracks.dropFirst()))
        #expect(queue.continuePlaying[0].id != initial.id)
        #expect(queue.history.map(\.track) == [tracks[1], track("queued"), tracks[2], track("similar")])
        let entries = queue.history + [try #require(queue.current)] + queue.continuePlaying
        #expect(Set(entries.map(\.id)).count == entries.count)
    }

    @Test func shuffledRepeatPeekSurvivesRestorationAndMatchesAdvance() throws {
        let tracks = songs(7)
        var queue = PlayQueue()
        var generator = SeededGenerator(seed: 79)
        queue.start(tracks, at: 3, shuffle: true, using: &generator)
        queue.setRepeat(.all)
        while queue.upcomingCount > 0 { queue.advance(using: &generator) }
        let beforePeek = queue
        let next = try #require(queue.peekNext())
        #expect(queue.peekNext() == next)
        #expect(queue == beforePeek)

        let data = try JSONEncoder().encode(queue)
        var restored = try JSONDecoder().decode(PlayQueue.self, from: data)
        #expect(restored == queue)
        #expect(restored.peekNext() == next)
        #expect(restored.advance(using: &generator) == next)
        let cycle = [try #require(restored.current)] + restored.continuePlaying
        #expect(Set(cycle.map(\.track)) == Set(tracks))
        #expect(cycle.count == tracks.count)
        #expect(Set((restored.history + cycle).map(\.id)).count == restored.history.count + cycle.count)

        while restored.upcomingCount > 0 { restored.advance(using: &generator) }
        let nextCycle = restored.peekNext()
        #expect(nextCycle != nil)
        #expect(restored.advance(using: &generator) == nextCycle)
    }

    @Test func repeatAllIncludesSongsRemovedFromTheCurrentPass() throws {
        var queue = PlayQueue()
        let tracks = songs(3)
        queue.start(tracks)
        queue.remove([try #require(queue.continuePlaying.first).id])
        queue.setRepeat(.all)
        #expect(queue.advance() == tracks[2])
        #expect(queue.advance() == tracks[0])
        #expect(queue.continuePlaying.map(\.track) == Array(tracks.dropFirst()))
    }

    @Test(arguments: [QueueEntry.Origin.context, .user, .autoplay])
    func previousReturnsCurrentToItsOrigin(_ origin: QueueEntry.Origin) throws {
        var queue = PlayQueue()
        queue.start([track("earlier")])
        let earlier = try #require(queue.current)
        switch origin {
        case .context:
            queue.start([track("current")])
        case .user:
            queue.playNext([track("current")])
            queue.advance()
        case .autoplay:
            queue.appendAutoplay([track("current")])
            queue.advance()
        }
        let current = try #require(queue.current)

        #expect(queue.previous() == earlier.track)
        #expect(queue.current == earlier)
        #expect(queue.history.isEmpty)
        #expect(queue.playingNext == (origin == .user ? [current] : []))
        #expect(queue.continuePlaying == (origin == .context ? [current] : []))
        #expect(queue.autoplay == (origin == .autoplay ? [current] : []))
        #expect(queue.advance() == current.track)
    }

    @Test func previousFromWhereAnAlbumStartedGoesThroughItsEarlierSongs() throws {
        var queue = PlayQueue()
        queue.start([track("before")])
        let before = try #require(queue.current)
        let album = songs(4)
        queue.start(album, at: 2)

        // What was played since the album started comes first.
        queue.advance()
        #expect(queue.previousEntry?.track == album[2])
        #expect(queue.previous() == album[2])
        let beforeStep = queue
        #expect(queue.previousEntry?.track == album[1])
        #expect(queue.previous() == album[1])
        guard case .backward = beforeStep.transition(to: queue) else {
            Issue.record("Expected the departing song to go back to the upcoming ones")
            return
        }
        // Songs that weren't played aren't listed as played.
        #expect(queue.history == [before])
        #expect(queue.continuePlaying.map(\.track) == [album[2], album[3]])
        #expect(queue.previous() == album[0])
        // The album's first song: then what played before the album.
        #expect(queue.previous() == before.track)
        #expect(queue.history.isEmpty)
        #expect(queue.advance() == album[0])
        #expect(queue.continuePlaying.map(\.track) == Array(album.dropFirst()))
    }

    /// Up Next's card and the page's colors know by this that a song which was left waits in the card again.
    @Test func aSongThatWasLeftComesNextAgain() throws {
        var queue = PlayQueue()
        queue.start(songs(3))
        let first = try #require(queue.current)
        let second = try #require(queue.nextEntry)
        queue.advance(userInitiated: true)
        #expect(queue.current == second)
        #expect(queue.nextEntry?.id != first.id)
        queue.previous()
        #expect(queue.current == first)
        #expect(queue.nextEntry == second)

        // The listener's own songs come before the rest of the album, and Autoplay's only while it is on.
        queue.playNext([track("chosen")])
        #expect(queue.nextEntry?.track == track("chosen"))
        var last = PlayQueue()
        last.start(songs(1))
        last.appendAutoplay([track("similar")])
        #expect(last.nextEntry?.track == (last.isAutoplayOn ? track("similar") : nil))
        last.setAutoplay(false)
        #expect(last.nextEntry == nil)
    }

    @Test func previousInAShuffledAlbumOnlyReturnsToPlayedSongs() {
        var queue = PlayQueue()
        queue.start(songs(4), at: 2, shuffle: true)
        #expect(queue.previousEntry == nil)
        #expect(queue.previous() == nil)
    }

    @Test func previousStillWorksInAQueueSavedByAnOlderVersion() throws {
        var queue = PlayQueue()
        queue.start([track("before")])
        queue.start(songs(3), at: 1)
        var saved = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(queue)) as? [String: Any])
        saved["lastBeforeContext"] = nil
        var restored = try JSONDecoder().decode(
            PlayQueue.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(restored.previous() == track("before"))
    }

    @Test func previousWithoutHistoryKeepsCurrentAndUpcomingUnchanged() {
        var queue = PlayQueue()
        queue.start(songs(3))
        let original = queue
        #expect(queue.previous() == nil)
        #expect(queue == original)
    }

    @Test func jumpIntoContinuePlayingArchivesEarlierSectionsInOrder() throws {
        var queue = PlayQueue()
        queue.start([track("older")])
        queue.start(songs(6))
        queue.playNext([track("a"), track("b")])
        queue.appendAutoplay([track("similar")])
        let history = queue.history
        let current = try #require(queue.current)
        let listener = queue.playingNext
        let context = queue.continuePlaying
        let autoplay = queue.autoplay

        queue.jump(to: context[2].id)

        #expect(queue.current == context[2])
        #expect(queue.history == history + [current] + listener + Array(context.prefix(2)))
        #expect(queue.playingNext.isEmpty)
        #expect(queue.continuePlaying == Array(context.dropFirst(3)))
        #expect(queue.autoplay == autoplay)
    }

    @Test func jumpIntoPlayingNextLeavesLaterSectionsInPlace() throws {
        var queue = PlayQueue()
        queue.start(songs(3))
        queue.playNext([track("a"), track("b"), track("c")])
        queue.appendAutoplay([track("similar")])
        let original = queue
        queue.jump(to: original.playingNext[1].id)

        #expect(queue.current == original.playingNext[1])
        #expect(queue.history == [try #require(original.current), original.playingNext[0]])
        #expect(queue.playingNext == [original.playingNext[2]])
        #expect(queue.continuePlaying == original.continuePlaying)
        #expect(queue.autoplay == original.autoplay)
    }

    @Test func jumpIntoAutoplayArchivesBothEarlierSections() throws {
        var queue = PlayQueue()
        queue.start(songs(3))
        queue.playNext([track("queued")])
        queue.appendAutoplay([track("a"), track("b"), track("c")])
        let original = queue
        queue.jump(to: original.autoplay[1].id)

        #expect(queue.current == original.autoplay[1])
        let skipped =
            [try #require(original.current)] + original.playingNext
            + original.continuePlaying + [original.autoplay[0]]
        #expect(queue.history == skipped)
        #expect(queue.playingNext.isEmpty)
        #expect(queue.continuePlaying.isEmpty)
        #expect(queue.autoplay == [original.autoplay[2]])
    }

    @Test func jumpIntoHistoryRestoresLaterEntriesAndCurrentToTheirSections() throws {
        var queue = PlayQueue()
        queue.start(songs(4))
        queue.playNext([track("u1"), track("u2")])
        queue.appendAutoplay([track("a1"), track("a2"), track("a3")])
        let context = [try #require(queue.current)] + queue.continuePlaying
        let listener = queue.playingNext
        let autoplay = queue.autoplay
        for _ in 0..<7 { queue.advance() }
        #expect(queue.current == autoplay[1])

        queue.jump(to: listener[0].id)

        #expect(queue.current == listener[0])
        #expect(queue.history == [context[0]])
        #expect(queue.playingNext == [listener[1]])
        #expect(queue.continuePlaying == Array(context.dropFirst()))
        #expect(queue.autoplay == autoplay)
        #expect(queue.previous() == context[0].track)
        #expect(queue.playingNext == listener)
    }

    /// With Autoplay off its section isn't shown, so its songs come back where they can be seen.
    @Test func goingBackWithAutoplayOffLeavesNoSongUnseen() throws {
        var queue = PlayQueue()
        queue.start(songs(3))
        queue.appendAutoplay([track("a1"), track("a2"), track("a3")])
        let context = [try #require(queue.current)] + queue.continuePlaying
        let picks = queue.autoplay
        for _ in 0..<4 { queue.advance() }
        #expect(queue.current == picks[1])
        queue.setAutoplay(false)
        #expect(queue.upcomingCount == 0)

        queue.jump(to: context[1].id)
        #expect(queue.autoplay.isEmpty)
        #expect(queue.continuePlaying == [context[2], picks[0], picks[1]])
        queue.advance()
        queue.advance()
        queue.previous()
        #expect(queue.autoplay.isEmpty)
        #expect(queue.continuePlaying == Array(picks.prefix(2)))
    }

    /// A song the listener dragged into Autoplay is theirs, not one of its picks.
    @Test func autoplaysPicksGoWithoutTheListenersOwnSongs() throws {
        var queue = PlayQueue()
        queue.start(songs(3))
        queue.appendAutoplay([track("a1"), track("a2")])
        let mine = try #require(queue.continuePlaying.last)
        queue.move(mine.id, to: .autoplay, at: 1)

        var renewed = queue
        renewed.clearAutoplay()
        #expect(renewed.autoplay == [mine])

        queue.setAutoplay(false)
        #expect(queue.autoplay.isEmpty)
        #expect(queue.continuePlaying.last == mine)
        // It keeps its new place when the listener goes past it and back.
        while queue.current != mine { queue.advance() }
        queue.previous()
        #expect(queue.continuePlaying == [mine])
    }

    @Test func unknownAndCurrentJumpsDoNothing() throws {
        var queue = PlayQueue()
        queue.start(songs(3))
        let original = queue
        queue.jump(to: UUID())
        queue.jump(to: try #require(queue.current).id)
        #expect(queue == original)
    }

    @Test func shuffleOnlyChangesContinuePlayingAndUsesTheSuppliedGenerator() {
        var queue = PlayQueue()
        queue.start(songs(10), at: 2)
        queue.playNext([track("queued")])
        queue.appendAutoplay([track("similar")])
        let original = queue
        var generator = SeededGenerator(seed: 103)
        var expectedGenerator = SeededGenerator(seed: 103)
        var expected = original.continuePlaying
        expected.shuffle(using: &expectedGenerator)

        queue.setShuffle(true, using: &generator)

        #expect(queue.continuePlaying == expected)
        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.playingNext == original.playingNext)
        #expect(queue.autoplay == original.autoplay)
        #expect(queue.isShuffled)
        let shuffled = queue
        queue.setShuffle(true, using: &generator)
        #expect(queue == shuffled)
    }

    @Test func unshuffleFollowsCurrentPositionAndHonorsPlayedRemovedAndMovedEntries() throws {
        let tracks = songs(8)
        var queue = PlayQueue()
        queue.start(tracks)
        var generator = SeededGenerator(seed: 127)
        queue.setShuffle(true, using: &generator)
        let fourth = try #require(queue.continuePlaying.first { $0.track == tracks[3] })
        queue.move(fourth.id, to: .continuePlaying, at: 0)
        queue.advance()
        let third = try #require(queue.continuePlaying.first { $0.track == tracks[2] })
        queue.move(third.id, to: .continuePlaying, at: 0)
        queue.advance()
        let fifth = try #require(queue.continuePlaying.first { $0.track == tracks[4] })
        queue.remove([fifth.id])
        let sixth = try #require(queue.continuePlaying.first { $0.track == tracks[5] })
        queue.move(sixth.id, to: .playingNext, at: 0)
        queue.playNext([track("user")])
        queue.move(try #require(queue.playingNext.first).id, to: .continuePlaying, at: 0)
        let history = queue.history

        queue.setShuffle(false)

        #expect(!queue.isShuffled)
        #expect(queue.current == third)
        #expect(queue.history == history)
        #expect(queue.history.map(\.track) == [tracks[0], tracks[3]])
        #expect(queue.continuePlaying.map(\.track) == [track("user"), tracks[6], tracks[7]])
        #expect(queue.playingNext == [sixth])
    }

    @Test func unshuffleUsesLatestContextPositionWhileAUserSongIsCurrent() {
        let tracks = songs(5)
        var queue = PlayQueue()
        queue.start(tracks, at: 2)
        var generator = SeededGenerator(seed: 151)
        queue.setShuffle(true, using: &generator)
        queue.playNext([track("user")])
        queue.advance()
        queue.setShuffle(false)

        #expect(queue.current?.track == track("user"))
        #expect(queue.continuePlaying.map(\.track) == Array(tracks[3...]))
        #expect(queue.history.map(\.track) == [tracks[2]])
    }

    @Test func shuffleTurnedOffAndOnAgainTakesTheLeftOutSongsBack() throws {
        let tracks = songs(10)
        var queue = PlayQueue()
        var generator = SeededGenerator(seed: 163)
        queue.start(tracks, at: 7, shuffle: true, using: &generator)
        #expect(queue.continuePlaying.count == 9)
        queue.setShuffle(false)
        #expect(queue.continuePlaying.map(\.track) == [tracks[8], tracks[9]])

        queue.setShuffle(true, using: &generator)

        #expect(queue.current?.track == tracks[7])
        #expect(Set(queue.continuePlaying.map(\.track)) == Set(tracks).subtracting([tracks[7]]))
        #expect(queue.continuePlaying.count == 9)
        // Turned on partway through an album that was in order, it still leaves out what was heard before.
        var inOrder = PlayQueue()
        inOrder.start(tracks, at: 7)
        inOrder.setShuffle(true, using: &generator)
        #expect(Set(inOrder.continuePlaying.map(\.track)) == [tracks[8], tracks[9]])
    }

    @Test func aLeftOutSongHeardMeanwhileDoesNotComeBack() throws {
        let tracks = songs(6)
        var queue = PlayQueue()
        var generator = SeededGenerator(seed: 167)
        queue.start(tracks, at: 3, shuffle: true, using: &generator)
        queue.setShuffle(false)
        // Previous goes to the song before in the album, which shuffle had left for later.
        #expect(queue.previous() == tracks[2])
        #expect(queue.advance() == tracks[3])
        let restored = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
        #expect(restored == queue)

        queue.setShuffle(true, using: &generator)

        #expect(queue.continuePlaying.count == 4)
        #expect(Set(queue.continuePlaying.map(\.track)) == [tracks[0], tracks[1], tracks[4], tracks[5]])
    }

    @Test func removeAffectsOnlyMatchingUpcomingOccurrences() throws {
        var queue = PlayQueue()
        queue.start([track("older")])
        queue.start(songs(3))
        queue.playNext([track("duplicate"), track("duplicate")])
        queue.appendAutoplay([track("a"), track("b")])
        let original = queue
        let current = try #require(queue.current)
        queue.remove([
            original.history[0].id, current.id, original.playingNext[0].id,
            original.continuePlaying[0].id, original.autoplay[0].id, UUID(),
        ])

        #expect(queue.current == current)
        #expect(queue.history == original.history)
        #expect(queue.playingNext == [original.playingNext[1]])
        #expect(queue.continuePlaying == [original.continuePlaying[1]])
        #expect(queue.autoplay == [original.autoplay[1]])
    }

    @Test func movePreservesIdentityAndOriginAndClampsDestinationIndices() throws {
        var queue = PlayQueue()
        queue.start(songs(3))
        queue.playNext([track("a"), track("b")])
        queue.appendAutoplay([track("similar")])
        let original = queue
        let context = original.continuePlaying[0]
        let a = original.playingNext[0]
        let b = original.playingNext[1]

        queue.move(context.id, to: .playingNext, at: 1)
        #expect(queue.playingNext == [a, context, b])
        #expect(queue.playingNext[1].origin == .context)
        queue.move(b.id, to: .continuePlaying, at: 0)
        #expect(queue.continuePlaying == [b, original.continuePlaying[1]])
        #expect(queue.continuePlaying[0].origin == .user)
        queue.move(a.id, to: .playingNext, at: 100)
        #expect(queue.playingNext == [context, a])
        queue.move(context.id, to: .continuePlaying, at: -100)
        #expect(queue.continuePlaying == [context, b, original.continuePlaying[1]])
        let beforeInvalidMoves = queue
        queue.move(try #require(queue.current).id, to: .playingNext, at: 0)
        queue.move(UUID(), to: .continuePlaying, at: 0)
        #expect(queue == beforeInvalidMoves)

        queue.clearPlayingNext()
        #expect(queue.playingNext.isEmpty)
        #expect(queue.continuePlaying == beforeInvalidMoves.continuePlaying)
        #expect(queue.current == original.current)
        #expect(queue.history == original.history)
        #expect(queue.autoplay == original.autoplay)
    }

    /// Cleared, the rest of an album is gone for good: Shuffle and Repeat bring back only what was not cleared.
    @Test func clearingContinuePlayingTakesItsSongsOutOfTheContext() throws {
        var queue = PlayQueue()
        queue.start(songs(6), at: 2)
        queue.playNext([track("user")])
        queue.appendAutoplay([track("similar")])
        let moved = try #require(queue.continuePlaying.first)
        queue.move(moved.id, to: .playingNext, at: 1)
        let before = queue

        queue.clearContinuePlaying()
        #expect(queue.continuePlaying.isEmpty)
        #expect(queue.current == before.current)
        #expect(queue.playingNext == before.playingNext)
        #expect(queue.autoplay == before.autoplay)
        #expect(queue.context == before.context)
        let kept = before.contextTracks.filter { song in !before.continuePlaying.contains { $0.track == song } }
        #expect(queue.contextTracks == kept)

        queue.setShuffle(true)
        #expect(queue.continuePlaying.isEmpty)
        queue.setShuffle(false)
        queue.setRepeat(.all)
        for _ in 0..<3 { queue.advance() }
        #expect(queue.advance() == kept.first)
        #expect(([queue.current].compactMap(\.self) + queue.continuePlaying).map(\.track) == kept)

        // Nothing left to clear leaves everything as it is.
        var empty = PlayQueue()
        empty.start([track("only")])
        let alone = empty
        empty.clearContinuePlaying()
        #expect(empty == alone)
    }

    /// Songs that turning Shuffle off left out don't come back with the next Shuffle either.
    @Test func clearedSongsStayOutOfAShuffledContext() throws {
        var queue = PlayQueue()
        queue.start(songs(8), at: 5, shuffle: true)
        queue.setShuffle(false)
        queue.clearContinuePlaying()
        queue.setShuffle(true)
        #expect(queue.continuePlaying.isEmpty)
        let restored = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
        #expect(restored == queue)
    }

    @Test func autoplayDeduplicatesUpcomingSongIDsAndObservesSettingsAndThreshold() throws {
        var queue = PlayQueue()
        queue.start(songs(2))
        queue.playNext([track("user")])
        #expect(queue.upcomingCount == 2)
        #expect(queue.needsAutoplay)
        var changedMetadata = track("2")
        changedMetadata.title = "Another title for the same song"
        queue.appendAutoplay([changedMetadata, track("user"), track("a"), track("a"), track("b")])
        queue.appendAutoplay([track("b")])
        #expect(queue.autoplay.map(\.track.id) == ["a", "b"])
        #expect(queue.autoplay.allSatisfy { $0.origin == .autoplay })
        #expect(!queue.needsAutoplay)
        queue.remove([queue.autoplay[1].id])
        #expect(queue.upcomingCount == 3)
        #expect(!queue.needsAutoplay)
        queue.remove([try #require(queue.autoplay.first).id])
        #expect(queue.needsAutoplay)

        queue.setRepeat(.all)
        #expect(!queue.needsAutoplay)
        queue.setRepeat(.one)
        #expect(!queue.needsAutoplay)
        queue.setRepeat(.off)
        #expect(queue.needsAutoplay)
        queue.appendAutoplay([track("a")])
        queue.setAutoplay(false)
        #expect(queue.autoplay.isEmpty)
        #expect(!queue.isAutoplayOn)
        #expect(!queue.needsAutoplay)
        queue.appendAutoplay([track("ignored")])
        #expect(queue.autoplay.isEmpty)
        // Turning it back on asks for fresh suggestions.
        queue.setAutoplay(true)
        #expect(queue.autoplay.isEmpty)
        #expect(queue.needsAutoplay)
        queue.appendAutoplay([track("a")])
        let beforeClear = queue
        queue.clearAutoplay()
        #expect(queue.autoplay.isEmpty)
        #expect(queue.current == beforeClear.current)
        #expect(queue.playingNext == beforeClear.playingNext)
        #expect(queue.continuePlaying == beforeClear.continuePlaying)
    }

    @Test func autoplayReactivationDiscardsOldSuggestionsAndKeepsExplicitQueue() {
        var queue = PlayQueue()
        queue.start(songs(2))
        queue.appendAutoplay([track("a"), track("b")])
        queue.setAutoplay(false)
        queue.playNext([track("b")])
        queue.setAutoplay(true)
        #expect(queue.autoplay.isEmpty)
        #expect(queue.playingNext.map(\.track.id) == ["b"])
        #expect(queue.needsAutoplay)
        queue.appendAutoplay([track("fresh"), track("b")])
        #expect(queue.autoplay.map(\.track.id) == ["fresh"])

        // A new context also starts fresh (Playing Next carries over, so two songs remain).
        queue.setAutoplay(false)
        queue.start(songs(2))
        queue.setAutoplay(true)
        #expect(queue.autoplay.isEmpty)
        #expect(queue.needsAutoplay)
    }

    @Test func autoplayMayRepeatEarlierSongsButExcludesCurrent() {
        var queue = PlayQueue()
        queue.start(songs(2))
        queue.advance()
        queue.appendAutoplay(songs(2))
        #expect(queue.autoplay.map(\.track) == [track("1")])
    }

    @Test func codablePreservesAllStateAndOriginalOrderForUnshuffle() throws {
        let tracks = songs(8)
        let context = QueueContext(kind: .playlist, id: "playlist", title: "Paper Moons")
        var queue = PlayQueue()
        queue.start(tracks, context: context)
        queue.advance()
        queue.playNext([track("u1"), track("u2")])
        queue.appendAutoplay([track("a1"), track("a2")])
        var generator = SeededGenerator(seed: 181)
        queue.setShuffle(true, using: &generator)
        queue.setRepeat(.all)
        let last = try #require(queue.continuePlaying.first { $0.track == tracks[7] })
        queue.move(last.id, to: .playingNext, at: 1)
        let removed = try #require(queue.continuePlaying.first { $0.track == tracks[5] })
        queue.remove([removed.id])

        let data = try JSONEncoder().encode(queue)
        var restored = try JSONDecoder().decode(PlayQueue.self, from: data)
        #expect(restored == queue)
        #expect(restored.context == context)
        restored.setShuffle(false)
        queue.setShuffle(false)
        #expect(restored == queue)
        #expect(restored.continuePlaying.map(\.track) == [tracks[2], tracks[3], tracks[4], tracks[6]])
        #expect(restored.playingNext.map(\.track) == [track("u1"), tracks[7], track("u2")])

        queue.setAutoplay(false)
        let disabledData = try JSONEncoder().encode(queue)
        #expect(try JSONDecoder().decode(PlayQueue.self, from: disabledData) == queue)
    }

    @Test func duplicateSongsHaveDistinctOccurrenceIdentities() throws {
        let song = track("duplicate")
        var queue = PlayQueue()
        queue.start([song, song, song])
        queue.playNext([song, song])
        let entries = [try #require(queue.current)] + queue.playingNext + queue.continuePlaying
        #expect(entries.count == 5)
        #expect(entries.allSatisfy { $0.track == song })
        #expect(Set(entries.map(\.id)).count == 5)

        queue.advance()
        var generator = SeededGenerator(seed: 211)
        queue.setShuffle(true, using: &generator)
        queue.setShuffle(false)
        #expect(queue.continuePlaying == Array(entries.suffix(2)))
    }
}

private struct SeededGenerator: RandomNumberGenerator {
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
