import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct QueueListOrderTests {
    @Test func autoplayLoadingIsVisibleWithoutResultsAndNeverBecomesTheNextSong() {
        var queue = PlayQueue()
        queue.start([PlayableTrack(id: "current", title: "Current", artist: "Juno Reyes")])
        let loading = QueueListOrder(queue: queue, autoplayRows: [], showsAutoplay: true, isLoadingAutoplay: true)
        #expect(loading.nextCard == nil)
        #expect(loading.nextCardItems.map(\.id) == [.afterThat, .header(.autoplay), .autoplayLoading])
        let finished = QueueListOrder(queue: queue, autoplayRows: [], showsAutoplay: true)
        #expect(finished.nextCardItems.map(\.id) == [.afterThat])
        queue.setAutoplay(false)
        let disabled = QueueListOrder(queue: queue, autoplayRows: [], showsAutoplay: true, isLoadingAutoplay: true)
        #expect(!disabled.nextCardItems.contains { $0.id == .autoplayLoading })
    }

    /// The queue moves on under a held row: it lands behind the song it was dropped behind.
    @Test func aRowDroppedAfterTheSongChangedLandsWhereItWasLetGo() {
        let ids = (0..<5).map { _ in UUID() }
        let (a, b, c, d, new) = (ids[0], ids[1], ids[2], ids[3], ids[4])
        // Nothing changed meanwhile.
        #expect(QueueListOrder.index(of: d, droppedAt: 1, in: [a, d, b, c], now: [a, b, c, d]) == 1)
        #expect(QueueListOrder.index(of: a, droppedAt: 2, in: [b, c, a, d], now: [a, b, c, d]) == 2)
        // The first song started playing.
        #expect(QueueListOrder.index(of: d, droppedAt: 1, in: [a, d, b, c], now: [b, c, d]) == 0)
        #expect(QueueListOrder.index(of: d, droppedAt: 2, in: [a, b, d, c], now: [b, c, d]) == 1)
        // A song arrived ahead, and one from another section is dropped at the end.
        #expect(QueueListOrder.index(of: d, droppedAt: 2, in: [a, b, d, c], now: [new, a, b, c, d]) == 3)
        #expect(QueueListOrder.index(of: d, droppedAt: 3, in: [a, b, c, d], now: [b, c]) == 2)
        #expect(QueueListOrder.index(of: d, droppedAt: 0, in: [d], now: []) == 0)
    }

    /// Turning Autoplay on and off is one change of the list each way: the Autoplay row keeps its
    /// place in the order, so it slides under the arriving card instead of leaving and coming back.
    @Test func autoplaysSongsArriveAndLeaveInOneStepAroundTheAutoplayRow() {
        var queue = PlayQueue()
        queue.start([PlayableTrack(id: "current", title: "Current", artist: "Juno Reyes")])
        let loading = QueueListOrder(queue: queue, autoplayRows: [], showsAutoplay: true, isLoadingAutoplay: true)
        #expect(loading.nextCardItems.map(\.id) == [.afterThat, .header(.autoplay), .autoplayLoading])

        queue.appendAutoplay(
            (1...3).map { PlayableTrack(id: "similar-\($0)", title: "Similar \($0)", artist: "Ada Mirren") })
        let arrived = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        #expect(
            arrived.nextCardItems.map(\.id) == [
                .afterThat, .header(.autoplay), .nextCard, .entry(queue.autoplay[1].id), .entry(queue.autoplay[2].id),
            ])
        #expect(arrived.nextCard?.entry?.id == queue.autoplay[0].id)

        queue.setAutoplay(false)
        let off = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: queue.isAutoplayOn)
        #expect(off.nextCardItems.map(\.id) == [.afterThat])
    }

    @Test func loadingPlaceholderPreservesNativeQueueReordering() {
        var queue = makeQueue()
        let order = QueueListOrder(
            queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true, isLoadingAutoplay: true)
        let moving = queue.playingNext[1]
        var ids = order.nextCardItems.map(\.id).filter { $0 != .entry(moving.id) }
        ids.insert(.entry(moving.id), at: ids.firstIndex(of: .autoplayLoading)!)
        let moves = order.moves(fromNextCardOrder: ids)
        #expect(!moves.isEmpty)
        apply(moves, to: &queue)
        #expect(queue.autoplay.last?.id == moving.id)
    }

    private func makeQueue() -> PlayQueue {
        func tracks(_ ids: [String]) -> [PlayableTrack] {
            ids.map { PlayableTrack(id: $0, title: $0, artist: "Juno Reyes") }
        }
        var queue = PlayQueue()
        queue.start(tracks(["current", "context-1", "context-2"]))
        queue.playNext(tracks(["next-1", "next-2", "next-3"]))
        queue.appendAutoplay(tracks(["autoplay-1", "autoplay-2"]))
        return queue
    }

    private func apply(_ plan: [QueueListOrder.Move], to queue: inout PlayQueue) {
        for move in plan { queue.move(move.entryID, to: move.section, at: move.index) }
    }

    private func finalIDs(
        moving entry: QueueEntry,
        to section: PlayQueue.Section,
        at index: Int,
        in order: QueueListOrder
    ) -> [QueueListOrder.ID] {
        var ids = order.items.map(\.id).filter { $0 != .entry(entry.id) }
        let header = ids.firstIndex(of: .header(section))!
        ids.insert(.entry(entry.id), at: header + 1 + index)
        return ids
    }

    @Test func downwardMoveUsesTheIndexAfterRemoval() {
        var queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(from: IndexSet(integer: 1), to: 4)
        apply(plan, to: &queue)

        #expect(queue.playingNext.map(\.track.id) == ["next-2", "next-3", "next-1"])
    }

    @Test func upwardMoveKeepsTheDestinationIndex() {
        var queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(from: IndexSet(integer: 3), to: 1)
        apply(plan, to: &queue)

        #expect(queue.playingNext.map(\.track.id) == ["next-3", "next-1", "next-2"])
    }

    @Test func aDropInsideAnotherSectionKeepsItsOccurrence() throws {
        var queue = makeQueue()
        let entry = try #require(queue.playingNext.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(from: IndexSet(integer: 1), to: 6)
        apply(plan, to: &queue)

        #expect(queue.continuePlaying.map(\.track.id) == ["context-1", "next-1", "context-2"])
        #expect(queue.continuePlaying[1] == entry)
    }

    @Test func aDropAfterAnEmptySectionHeaderTargetsThatSection() {
        var queue = makeQueue()
        queue.remove(Set(queue.continuePlaying.map(\.id)))
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(from: IndexSet(integer: 1), to: 5)
        apply(plan, to: &queue)

        #expect(queue.continuePlaying.map(\.track.id) == ["next-1"])
    }

    @Test func autoplayCanMoveBackToPlayingNext() {
        var queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(from: IndexSet(integer: 8), to: 1)
        apply(plan, to: &queue)

        #expect(queue.playingNext.map(\.track.id) == ["autoplay-1", "next-1", "next-2", "next-3"])
        #expect(queue.autoplay.map(\.track.id) == ["autoplay-2"])
    }

    @Test func playingNextCanMoveToTheEndOfAutoplay() {
        var queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(from: IndexSet(integer: 1), to: order.items.count)
        apply(plan, to: &queue)

        #expect(queue.autoplay.map(\.track.id) == ["autoplay-1", "autoplay-2", "next-1"])
    }

    @Test func multipleRowsKeepTheirOrderAcrossASectionBoundary() {
        var queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(from: IndexSet([1, 2]), to: 6)
        apply(plan, to: &queue)

        #expect(queue.playingNext.map(\.track.id) == ["next-3"])
        #expect(queue.continuePlaying.map(\.track.id) == ["context-1", "next-1", "next-2", "context-2"])
    }

    @Test func finalOrderMovesDownwardOnceWithAnIndexAfterRemoval() throws {
        var queue = makeQueue()
        let entry = try #require(queue.playingNext.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(to: finalIDs(moving: entry, to: .playingNext, at: 2, in: order))
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .playingNext, index: 2)])
        #expect(queue.playingNext.map(\.track.id) == ["next-2", "next-3", "next-1"])
    }

    @Test func finalOrderMovesUpwardOnce() throws {
        var queue = makeQueue()
        let entry = try #require(queue.playingNext.last)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(to: finalIDs(moving: entry, to: .playingNext, at: 0, in: order))
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .playingNext, index: 0)])
        #expect(queue.playingNext.map(\.track.id) == ["next-3", "next-1", "next-2"])
    }

    @Test func finalOrderMovesPlayingNextIntoContinuePlaying() throws {
        var queue = makeQueue()
        let entry = try #require(queue.playingNext.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(to: finalIDs(moving: entry, to: .continuePlaying, at: 1, in: order))
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .continuePlaying, index: 1)])
        #expect(queue.playingNext.map(\.track.id) == ["next-2", "next-3"])
        #expect(queue.continuePlaying.map(\.track.id) == ["context-1", "next-1", "context-2"])
    }

    @Test func finalOrderMovesContinuePlayingToPlayingNextTop() throws {
        var queue = makeQueue()
        let entry = try #require(queue.continuePlaying.last)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(to: finalIDs(moving: entry, to: .playingNext, at: 0, in: order))
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .playingNext, index: 0)])
        #expect(queue.playingNext.map(\.track.id) == ["context-2", "next-1", "next-2", "next-3"])
        #expect(queue.continuePlaying.map(\.track.id) == ["context-1"])
    }

    @Test func finalOrderMovesIntoAutoplay() throws {
        var queue = makeQueue()
        let entry = try #require(queue.playingNext.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(to: finalIDs(moving: entry, to: .autoplay, at: 2, in: order))
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .autoplay, index: 2)])
        #expect(queue.autoplay.map(\.track.id) == ["autoplay-1", "autoplay-2", "next-1"])
    }

    @Test func finalOrderAcceptsAnEntryDirectlyAfterEachUpcomingHeader() throws {
        for section in [PlayQueue.Section.playingNext, .continuePlaying, .autoplay] {
            var queue = makeQueue()
            let entry = try #require(section == .autoplay ? queue.continuePlaying.last : queue.autoplay.last)
            let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
            let final = finalIDs(moving: entry, to: section, at: 0, in: order)

            let plan = order.moves(to: final)
            apply(plan, to: &queue)

            #expect(plan.count == 1)
            #expect(plan.first?.section == section)
            #expect(plan.first?.index == 0)
            #expect(
                QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true).items.map(\.id) == final
            )
        }
    }

    @Test func finalOrderCanDropDirectlyAfterAnEmptyContinuePlayingHeader() throws {
        var queue = makeQueue()
        queue.remove(Set(queue.continuePlaying.map(\.id)))
        let entry = try #require(queue.playingNext.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let final = finalIDs(moving: entry, to: .continuePlaying, at: 0, in: order)

        let plan = order.moves(to: final)
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .continuePlaying, index: 0)])
        #expect(
            QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true).items.map(\.id) == final)
    }

    @Test func aDropIntoPartiallyFilledAutoplayKeepsUnshownSuggestionsAfterTheDrop() throws {
        var queue = makeQueue()
        let entry = try #require(queue.playingNext.first)
        let visible = Array(queue.autoplay.prefix(1))
        let order = QueueListOrder(queue: queue, autoplayRows: visible, showsAutoplay: true)
        let final = finalIDs(moving: entry, to: .autoplay, at: 1, in: order)

        let plan = order.moves(to: final)
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .autoplay, index: 1)])
        #expect(queue.autoplay.map(\.track.id) == ["autoplay-1", "next-1", "autoplay-2"])
        #expect(
            QueueListOrder(queue: queue, autoplayRows: Array(queue.autoplay.prefix(2)), showsAutoplay: true).items.map(
                \.id) == final)
    }

    @Test func aHeaderBoundaryMoveDoesNotNeedAChangeInRelativeEntryOrder() throws {
        var queue = makeQueue()
        let entry = try #require(queue.playingNext.last)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let final = finalIDs(moving: entry, to: .continuePlaying, at: 0, in: order)

        let plan = order.moves(to: final)
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .continuePlaying, index: 0)])
        #expect(
            order.items.compactMap { $0.entry?.id }
                == final.compactMap { id -> UUID? in
                    if case .entry(let entryID) = id { return entryID }
                    return nil
                })
        #expect(
            QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true).items.map(\.id) == final)
    }

    @Test func finalOrderPlansMultipleChangesWithoutMovingUnchangedNeighbors() throws {
        var queue = makeQueue()
        let next = try #require(queue.playingNext.first)
        let context = try #require(queue.continuePlaying.last)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        var final = finalIDs(moving: next, to: .continuePlaying, at: 1, in: order)
        final.removeAll { $0 == .entry(context.id) }
        let playingNextHeader = try #require(final.firstIndex(of: .header(.playingNext)))
        final.insert(.entry(context.id), at: playingNextHeader + 1)

        let plan = order.moves(to: final)
        apply(plan, to: &queue)

        #expect(plan.count == 2)
        #expect(Set(plan.map(\.entryID)) == Set([next.id, context.id]))
        #expect(
            QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true).items.map(\.id) == final)
    }

    @Test func unchangedFinalOrderHasNoMoves() {
        let queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        #expect(order.moves(to: order.items.map(\.id)).isEmpty)
    }

    @Test func historyItemsPrecedeUpcomingSectionsAndHaveNoUpcomingSection() throws {
        var queue = makeQueue()
        queue.advance(userInitiated: true)
        let entry = try #require(queue.history.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        #expect(order.items[0] == .init(section: nil, entry: nil, index: 0))
        #expect(order.items[0].id == .historyHeader)
        #expect(order.items[1] == .init(section: nil, entry: entry, index: 0))
        #expect(order.items[2].id == .header(.playingNext))
    }

    @Test func anEmptyHistoryHasNoHeader() {
        let queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        #expect(!order.items.map(\.id).contains(.historyHeader))
        #expect(order.items.first?.id == .header(.playingNext))
    }

    @Test func historyCannotMoveOrReceiveUpcomingEntries() throws {
        var queue = makeQueue()
        queue.advance(userInitiated: true)
        let history = try #require(queue.history.first)
        let next = try #require(queue.playingNext.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let historyToUpcoming = finalIDs(moving: history, to: .playingNext, at: 0, in: order)
        var upcomingToHistory = order.items.map(\.id)
        upcomingToHistory.removeAll { $0 == .entry(next.id) }
        upcomingToHistory.insert(.entry(next.id), at: 1)

        #expect(order.moves(to: historyToUpcoming).isEmpty)
        #expect(order.moves(to: upcomingToHistory).isEmpty)
        #expect(order.moves(from: IndexSet(integer: 1), to: order.items.count).isEmpty)
        #expect(order.moves(from: IndexSet(integer: 3), to: 1).isEmpty)
    }

    @Test func upcomingMovesKeepHistoryInPlace() throws {
        var queue = makeQueue()
        queue.advance(userInitiated: true)
        let history = queue.history
        let entry = try #require(queue.continuePlaying.last)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let final = finalIDs(moving: entry, to: .playingNext, at: 0, in: order)

        let plan = order.moves(to: final)
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .playingNext, index: 0)])
        #expect(queue.history == history)
        #expect(
            QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true).items.map(\.id) == final)
    }

    @Test func anInsertionMoveIgnoresSelectedHistoryRows() throws {
        var queue = makeQueue()
        queue.advance(userInitiated: true)
        let history = queue.history
        let entry = try #require(queue.playingNext.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        let plan = order.moves(from: IndexSet([1, 3]), to: order.items.count)
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: entry.id, section: .autoplay, index: 2)])
        #expect(queue.history == history)
        #expect(queue.autoplay.last == entry)
    }

    @Test func finalOrderRejectsReorderedHistoryWhileAcceptingItsUnchangedPrefix() {
        var queue = makeQueue()
        queue.advance(userInitiated: true)
        queue.advance(userInitiated: true)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        var final = order.items.map(\.id)
        final.swapAt(1, 2)

        #expect(order.moves(to: final).isEmpty)
        #expect(order.moves(to: order.items.map(\.id)).isEmpty)
    }

    @Test func finalOrderRejectsMissingDuplicateUnknownAndReorderedHeaderIDs() throws {
        let queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let original = order.items.map(\.id)
        var missing = original
        missing.removeLast()
        var duplicate = original
        duplicate[1] = duplicate[2]
        var unknown = original
        unknown[1] = .entry(UUID())
        var headers = original
        let continuePlaying = try #require(headers.firstIndex(of: .header(.continuePlaying)))
        headers.swapAt(0, continuePlaying)
        var beforeHeader = original
        beforeHeader.swapAt(0, 1)

        #expect(order.moves(to: missing).isEmpty)
        #expect(order.moves(to: duplicate).isEmpty)
        #expect(order.moves(to: unknown).isEmpty)
        #expect(order.moves(to: headers).isEmpty)
        #expect(order.moves(to: beforeHeader).isEmpty)
    }

    @Test func hiddenAutoplayHasNoHeaderAndAcceptsUpcomingReordering() throws {
        var queue = makeQueue()
        let entry = try #require(queue.playingNext.last)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: false)
        let final = finalIDs(moving: entry, to: .continuePlaying, at: 0, in: order)

        let plan = order.moves(to: final)
        apply(plan, to: &queue)

        #expect(!order.items.map(\.id).contains(.header(.autoplay)))
        #expect(plan == [.init(entryID: entry.id, section: .continuePlaying, index: 0)])
        #expect(
            QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: false).items.map(\.id) == final)
    }

    @Test func nextCardPrefersPlayingNextThenContextThenAutoplay() throws {
        var queue = makeQueue()
        var order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        #expect(order.nextCard?.entry == queue.playingNext.first)
        #expect(order.nextCard?.section == .playingNext)

        queue.clearPlayingNext()
        order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        #expect(order.nextCard?.entry == queue.continuePlaying.first)
        #expect(order.nextCard?.section == .continuePlaying)

        queue.remove(Set(queue.continuePlaying.map(\.id)))
        order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let card = try #require(order.nextCard)
        #expect(card.entry == queue.autoplay.first)
        #expect(card.section == .autoplay)
        #expect(card.index == 0)
    }

    @Test func portraitHasOneStableCardAndKeepsOriginalRowIndices() throws {
        let queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let next = try #require(queue.playingNext.first)
        let items = order.nextCardItems

        // The Up next label comes first, then the card under its own section's heading.
        #expect(items.first?.id == .afterThat)
        #expect(items.dropFirst().first?.id == .header(.playingNext))
        #expect(items.dropFirst(2).first?.id == .nextCard)
        #expect(items.dropFirst(2).first?.entry == next)
        #expect(!items.map(\.id).contains(.entry(next.id)))
        #expect(items.filter { $0.entry?.id == next.id }.count == 1)
        #expect(items.first { $0.id == .entry(queue.playingNext[1].id) }?.index == 1)
    }

    @Test func portraitOmitsGroupsWithNoRowsAfterTheCard() {
        var queue = makeQueue()
        queue.remove(Set(queue.playingNext.dropFirst().map(\.id)))
        queue.remove(Set(queue.continuePlaying.map(\.id)))
        queue.clearAutoplay()
        let order = QueueListOrder(queue: queue, autoplayRows: [], showsAutoplay: true)

        #expect(order.nextCardItems.map(\.id) == [.afterThat, .header(.playingNext), .nextCard])
        // The roomy layout retains its empty reorder destinations.
        #expect(order.items.map(\.id).contains(.header(.continuePlaying)))
    }

    @Test func emptyPortraitKeepsControlsWithoutEmptyGroupHeaders() {
        let queue = PlayQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: [], showsAutoplay: true)

        #expect(order.nextCard == nil)
        #expect(order.nextCardItems.map(\.id) == [.afterThat])
    }

    @Test func theCardUsesOccurrenceIdentityAndIgnoresHistory() throws {
        var queue = makeQueue()
        queue.advance(userInitiated: true)
        let repeated = try #require(queue.history.first?.track)
        queue.playNext([repeated, repeated])
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let card = try #require(order.nextCard)

        #expect(card.entry == queue.playingNext.first)
        #expect(card.entry?.id != queue.history.first?.id)
        #expect(order.nextCardItems.filter { $0.entry?.track.id == repeated.id }.count == 3)
        #expect(order.nextCardItems.map(\.id).contains(.entry(queue.playingNext[1].id)))
    }

    @Test func removingOrMovingTheCardPromotesTheNextOccurrence() throws {
        var queue = makeQueue()
        let first = try #require(queue.playingNext.first)
        let second = queue.playingNext[1]
        queue.move(first.id, to: .continuePlaying, at: queue.continuePlaying.count)
        var order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)

        #expect(order.nextCard?.entry == second)
        #expect(order.nextCardItems.map(\.id).contains(.entry(first.id)))

        queue.remove([second.id])
        order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        #expect(order.nextCard?.entry == queue.playingNext.first)
        #expect(!order.nextCardItems.contains { $0.entry?.id == second.id })
    }

    @Test func disabledAutoplayFadingRowsCannotBecomeTheNextCard() {
        var queue = makeQueue()
        queue.clearPlayingNext()
        queue.remove(Set(queue.continuePlaying.map(\.id)))
        let fading = queue.autoplay
        queue.setAutoplay(false)
        let order = QueueListOrder(queue: queue, autoplayRows: fading, showsAutoplay: true)

        #expect(order.nextCard == nil)
        #expect(!order.nextCardItems.map(\.id).contains(.nextCard))
        #expect(order.nextCardItems.compactMap(\.entry) == fading)
    }

    @Test func aSkipPromotesTheNextRowWithoutChangingCardIdentity() throws {
        var queue = makeQueue()
        let before = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let following = queue.playingNext[1]
        queue.advance(userInitiated: true)
        let after = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let card = try #require(after.nextCardItems.first { $0.id == .nextCard })

        #expect(card.entry == following)
        #expect(before.nextCardItems.first { $0.id == .nextCard }?.id == card.id)
        #expect(!after.nextCardItems.map(\.id).contains(.entry(following.id)))
        #expect(
            after.nextCardItems.prefix { $0.section == nil }.map(\.id) == [
                .historyHeader, .historyEntry(queue.history[0].id),
            ])
    }

    @Test func portraitReorderingCountsTheCardAtItsOriginalSectionIndex() throws {
        var queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let moving = try #require(queue.playingNext.last)
        var final = order.nextCardItems.map(\.id)
        final.removeAll { $0 == .entry(moving.id) }
        // Right under the card: second in Playing Next, whose heading is above the card.
        let card = try #require(final.firstIndex(of: .nextCard))
        final.insert(.entry(moving.id), at: card + 1)

        let plan = order.moves(fromNextCardOrder: final)
        apply(plan, to: &queue)

        #expect(plan.count == 1)
        #expect(plan.first?.index != 0)
        #expect(queue.playingNext.map(\.track.id) == ["next-1", "next-3", "next-2"])
        #expect(
            QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true).nextCardItems.map(\.id)
                == final)
    }

    /// Dropped just above the next-song card, a song plays next: it goes first in Playing Next, ahead of the card's.
    @Test func aSongDroppedAboveTheCardPlaysNext() throws {
        var queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let card = try #require(order.nextCard?.entry)
        let moving = try #require(queue.autoplay.last)
        var final = order.nextCardItems.map(\.id)
        final.removeAll { $0 == .entry(moving.id) }
        let cardIndex = try #require(final.firstIndex(of: .nextCard))
        final.insert(.entry(moving.id), at: cardIndex)

        let plan = order.moves(fromNextCardOrder: final)
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: moving.id, section: .playingNext, index: 0)])
        #expect(queue.playingNext.first?.id == moving.id)
        #expect(queue.playingNext.dropFirst().first?.id == card.id)
    }

    @Test func portraitReorderingRestoresHiddenHeadersAndKeepsHistory() throws {
        var queue = makeQueue()
        queue.advance(userInitiated: true)
        queue.clearPlayingNext()
        let history = queue.history
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let moving = try #require(queue.autoplay.last)
        var final = order.nextCardItems.map(\.id)
        final.removeAll { $0 == .entry(moving.id) }
        // The card is Continue Playing's first song, under its heading; right under the card is its second.
        let card = try #require(final.firstIndex(of: .nextCard))
        final.insert(.entry(moving.id), at: card + 1)

        let plan = order.moves(fromNextCardOrder: final)
        apply(plan, to: &queue)

        #expect(plan == [.init(entryID: moving.id, section: .continuePlaying, index: 1)])
        #expect(queue.history == history)
        #expect(
            QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true).nextCardItems.map(\.id)
                == final)
    }

    @Test func aReorderHidesTheHeaderOfTheGroupItEmpties() throws {
        var queue = makeQueue()
        queue.remove([queue.continuePlaying[0].id])
        let moving = try #require(queue.continuePlaying.first)
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        var final = order.nextCardItems.map(\.id)
        final.removeAll { $0 == .entry(moving.id) }
        let autoplay = try #require(final.firstIndex(of: .header(.autoplay)))
        final.insert(.entry(moving.id), at: autoplay + 1)

        let plan = order.moves(fromNextCardOrder: final)
        apply(plan, to: &queue)
        let displayed = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true).nextCardItems

        #expect(plan == [.init(entryID: moving.id, section: .autoplay, index: 0)])
        #expect(displayed.map(\.id) == final.filter { $0 != .header(.continuePlaying) })
    }

    @Test func portraitRejectsMovingTheCardControlsOrGroupHeaders() throws {
        let queue = makeQueue()
        let order = QueueListOrder(queue: queue, autoplayRows: queue.autoplay, showsAutoplay: true)
        let original = order.nextCardItems.map(\.id)
        var card = original
        card.swapAt(0, 3)
        var controls = original
        controls.swapAt(1, 2)
        var headers = original
        let context = try #require(headers.firstIndex(of: .header(.continuePlaying)))
        headers.swapAt(1, context)

        #expect(order.moves(fromNextCardOrder: card).isEmpty)
        #expect(order.moves(fromNextCardOrder: controls).isEmpty)
        #expect(order.moves(fromNextCardOrder: headers).isEmpty)
        #expect(order.moves(fromNextCardOrder: original).isEmpty)
        #expect(order.moves(fromNextCardOrder: Array(original.dropLast())).isEmpty)
    }
}

struct QueueListHeightsTests {
    @Test func defaultTextUsesMinimumSongAndHeaderHeights() {
        let heights = QueueListHeights(subheadline: 18, footnote: 15, headline: 20, isAccessibilitySize: false)

        #expect(heights.song == 54)
        #expect(heights.header == 44)
        #expect(heights.continuePlaying(hasContext: false) == 44)
        #expect(heights.continuePlaying(hasContext: true) == 52)
    }

    @Test func largerTextRoundsUpToFitBothSongLines() {
        let heights = QueueListHeights(subheadline: 28.2, footnote: 23.2, headline: 31.2, isAccessibilitySize: false)

        #expect(heights.song == 64)
        #expect(heights.header == 48)
        #expect(heights.continuePlaying(hasContext: false) == 48)
        #expect(heights.continuePlaying(hasContext: true) == 74)
    }

    @Test func accessibilityAllowsTwoContextLines() {
        let heights = QueueListHeights(subheadline: 42.2, footnote: 36.2, headline: 46.2, isAccessibilitySize: true)

        #expect(heights.song == 133)
        #expect(heights.header == 63)
        #expect(heights.continuePlaying(hasContext: false) == 63)
        #expect(heights.continuePlaying(hasContext: true) == 145)
    }

    @Test func queueButtonsKeepOneLineUntilTheyStack() {
        let standard = QueueListHeights(subheadline: 18, footnote: 15, headline: 20, isAccessibilitySize: false)
        #expect(standard.buttons(count: 3) == 54)
        #expect(standard.buttons(count: 2) == 54)

        // Stacked, each button keeps its 44-point touch height, or more for its text, with 8 points between.
        let stacked = QueueListHeights(subheadline: 42.2, footnote: 36.2, headline: 46.2, isAccessibilitySize: true)
        #expect(stacked.buttons(count: 3) == 45 * 3 + 16 + 18)
        #expect(stacked.buttons(count: 2) == 45 * 2 + 8 + 18)
    }

    @Test func historyHeightIncludesAHeaderOnlyForNonemptyHistory() {
        let heights = QueueListHeights(subheadline: 18, footnote: 15, headline: 20, isAccessibilitySize: false)

        #expect(heights.historyHeight(rowCount: 0) == 0)
        #expect(heights.historyHeight(rowCount: 1) == 98)
        #expect(heights.historyHeight(rowCount: 3) == 206)
    }

    @Test func historyOffsetTracksFirstLastAndMultipleRows() {
        let heights = QueueListHeights(subheadline: 18, footnote: 15, headline: 20, isAccessibilitySize: false)

        #expect(heights.historyOffsetDelta(from: 0, to: 1) == 98)
        #expect(heights.historyOffsetDelta(from: 1, to: 0) == -98)
        #expect(heights.historyOffsetDelta(from: 1, to: 2) == 54)
        #expect(heights.historyOffsetDelta(from: 4, to: 1) == -162)
        #expect(heights.historyOffsetDelta(from: 0, to: 5) == 314)
        #expect(heights.historyOffsetDelta(from: 5, to: 0) == -314)
        #expect(heights.historyOffsetDelta(from: 5, to: 5) == 0)
    }
}

/// The pull of the queue's section labels.
struct QueueSnapTests {
    private let stops: [CGFloat] = [0, 600, 1_400]
    /// One song row at the standard text size.
    private let song: CGFloat = 54

    private func rest(
        _ target: CGFloat, speed: CGFloat = 0.4, limit: CGFloat = 2_000, reach: CGFloat? = nil
    ) -> CGFloat? {
        QueueSnap.rest(target: target, speed: speed, stops: stops, limit: limit, reach: reach ?? song)
    }

    @Test func aScrollGoingToStopWithinASongOfALabelRestsOnIt() {
        #expect(rest(640) == 600)
        #expect(rest(560, speed: -1.2) == 600)
        // Let go without a flick, a little past the top label.
        #expect(rest(45, speed: 0) == 0)
    }

    /// From further than about a song the pull got in the way of scrolling precisely.
    @Test func furtherThanASongFromAnyLabelTheListRestsWhereItStops() {
        #expect(rest(660) == nil)
        #expect(rest(540 - 1) == nil)
        #expect(rest(1_000) == nil)
        // A test build's longer reach takes it again.
        #expect(rest(660, reach: song * 1.5) == 600)
    }

    @Test func aHardFlickTravelsFreely() {
        #expect(rest(620, speed: 3) == 600)
        #expect(rest(620, speed: 3.5) == nil)
        #expect(rest(620, speed: -6) == nil)
    }

    @Test func aLabelTheListCannotScrollToIsNeverWhereItRests() {
        #expect(rest(1_380, speed: 0, limit: 1_300) == nil)
        #expect(QueueSnap.rest(target: 40, speed: 0, stops: [], limit: 2_000, reach: song) == nil)
    }

    /// The end of the list is a resting place too: a short list's last songs sat under a label's pull.
    @Test func theEndOfAShortListCanBeReached() {
        let shortStops: [CGFloat] = [0, 90]
        #expect(QueueSnap.rest(target: 40, speed: 0, stops: shortStops, limit: 50, reach: song * 1.5) == nil)
        #expect(QueueSnap.rest(target: 50, speed: 0.4, stops: shortStops, limit: 50, reach: song * 1.5) == nil)
        // Nearer the label than the end, the label still takes it.
        #expect(QueueSnap.rest(target: 15, speed: 0, stops: shortStops, limit: 50, reach: song * 1.5) == 0)
    }

    @Test func theStandardReachIsASongAndAHalf() {
        #expect(QueueSnap.standardReach == 1.5)
    }

    /// A slow release has no momentum to bend, so the list springs to the label; a moving one is steered there.
    @Test func onlyASlowReleaseSprings() {
        #expect(QueueSnap.springs(speed: 0))
        #expect(QueueSnap.springs(speed: -0.2))
        #expect(!QueueSnap.springs(speed: 0.4))
        #expect(!QueueSnap.springs(speed: -1.2))
    }
}

struct QueueListHoldTests {
    /// Under the cover's page or the lyrics nobody sees the list, so a change may wait for a quiet moment.
    @Test func aListWhosePaneIsNotShowingWaits() {
        #expect(QueueListHold.holds(isPresented: false, hasContent: true))
    }

    @Test func theShowingListNeverWaits() {
        #expect(!QueueListHold.holds(isPresented: true, hasContent: true))
    }

    /// The first rows are built when the player opens, seen or not: an empty list has nothing to catch up from.
    @Test func theFirstFillNeverWaits() {
        #expect(!QueueListHold.holds(isPresented: false, hasContent: false))
        #expect(!QueueListHold.holds(isPresented: true, hasContent: false))
    }
}

struct QueueReorderPlaceTests {
    /// Held anywhere over the taller card, a song goes to one place and stays there.
    @Test func aSongHeldOverTheCardDoesNotGoBackAndForth() {
        let song: CGFloat = 54
        let card: CGFloat = 88
        for step in 0...280 {
            let y = CGFloat(step) / 2
            // The card's row is 1 and the song's 2, or the other way round.
            var songIsAbove = false
            var changes = 0
            for _ in 0..<10 {
                let cardFrame = CGRect(x: 0, y: songIsAbove ? song : 0, width: 300, height: card)
                guard cardFrame.minY <= y, y < cardFrame.maxY else { break }
                let current = songIsAbove ? 1 : 2
                let target = QueueReorderPlace.target(
                    proposed: songIsAbove ? 2 : 1, current: current, y: y, over: cardFrame, height: song)
                if target == current { break }
                songIsAbove.toggle()
                changes += 1
            }
            #expect(changes <= 1, "held at \(y)")
        }
    }

    @Test func songsOfOneHeightChangePlacesHalfWay() {
        let above = CGRect(x: 0, y: 0, width: 300, height: 54)
        #expect(QueueReorderPlace.target(proposed: 1, current: 2, y: 53, over: above, height: 54) == 1)
        let below = CGRect(x: 0, y: 108, width: 300, height: 54)
        #expect(QueueReorderPlace.target(proposed: 3, current: 2, y: 109, over: below, height: 54) == 3)
    }
}
