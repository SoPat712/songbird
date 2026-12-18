import Foundation
import ServerKit
import Testing

struct PlaylistReorderPlanTests {
    @Test func singleEntryMovesUpAndDown() throws {
        try expectMove(
            ["a", "b", "c", "d", "e"], source: [3], destination: 1,
            expected: ["a", "d", "b", "c", "e"],
            moves: [.init(entryID: "d", destinationIndex: 1)])
        try expectMove(
            ["a", "b", "c", "d", "e"], source: [1], destination: 5,
            expected: ["a", "c", "d", "e", "b"],
            moves: [.init(entryID: "b", destinationIndex: 4)])
    }

    @Test func contiguousEntriesMoveUpAndDownInOppositeExecutionOrders() throws {
        try expectMove(
            ["a", "b", "c", "d", "e", "f"], source: [3, 4], destination: 1,
            expected: ["a", "d", "e", "b", "c", "f"],
            moves: [
                .init(entryID: "d", destinationIndex: 1),
                .init(entryID: "e", destinationIndex: 2),
            ])
        try expectMove(
            ["a", "b", "c", "d", "e", "f"], source: [1, 2], destination: 6,
            expected: ["a", "d", "e", "f", "b", "c"],
            moves: [
                .init(entryID: "c", destinationIndex: 5),
                .init(entryID: "b", destinationIndex: 4),
            ])
    }

    @Test func discontiguousEntriesCanStraddleTheDestination() throws {
        try expectMove(
            ["a", "b", "c", "d", "e", "f"], source: [0, 2, 5], destination: 4,
            expected: ["b", "d", "a", "c", "f", "e"],
            moves: [
                .init(entryID: "c", destinationIndex: 3),
                .init(entryID: "a", destinationIndex: 2),
                .init(entryID: "f", destinationIndex: 4),
            ])
    }

    @Test func discontiguousEntriesMoveToBothEdges() throws {
        try expectMove(
            ["a", "b", "c", "d", "e"], source: [1, 3], destination: 0,
            expected: ["b", "d", "a", "c", "e"],
            moves: [
                .init(entryID: "b", destinationIndex: 0),
                .init(entryID: "d", destinationIndex: 1),
            ])
        try expectMove(
            ["a", "b", "c", "d", "e"], source: [1, 3], destination: 5,
            expected: ["a", "c", "e", "b", "d"],
            moves: [
                .init(entryID: "d", destinationIndex: 4),
                .init(entryID: "b", destinationIndex: 3),
            ])
    }

    @Test func duplicateSongsUseDistinctPlaylistEntryIDs() throws {
        let entries = ["song-a-first-entry", "song-b-entry", "song-a-second-entry"]
        try expectMove(
            entries, source: [2], destination: 0,
            expected: ["song-a-second-entry", "song-a-first-entry", "song-b-entry"],
            moves: [.init(entryID: "song-a-second-entry", destinationIndex: 0)])
    }

    @Test func unchangedOrdersRequireNoServerMoves() throws {
        let entries = ["a", "b", "c", "d"]
        for destination in 1...3 {
            try expectMove(entries, source: [1, 2], destination: destination, expected: entries, moves: [])
        }
        try expectMove(entries, source: [], destination: 4, expected: entries, moves: [])
        try expectMove(entries, source: [0, 1, 2, 3], destination: 2, expected: entries, moves: [])
        try expectMove([], source: [], destination: 0, expected: [], moves: [])
    }

    @Test func invalidInputsDoNotProducePlans() {
        #expect(PlaylistReorderPlan(entryIDs: ["a", "b"], fromOffsets: [2], toOffset: 0) == nil)
        #expect(PlaylistReorderPlan(entryIDs: ["a", "b"], fromOffsets: [0], toOffset: -1) == nil)
        #expect(PlaylistReorderPlan(entryIDs: ["a", "b"], fromOffsets: [0], toOffset: 3) == nil)
        #expect(PlaylistReorderPlan(entryIDs: ["same", "same"], fromOffsets: [0], toOffset: 2) == nil)
    }

    @Test func everySmallSelectionMatchesSwiftUIDragSemantics() throws {
        for count in 0...7 {
            let original = (0..<count).map { "entry-\($0)" }
            for mask in 0..<(1 << count) {
                let selected = original.indices.filter { mask & (1 << $0) != 0 }
                let source = IndexSet(selected)
                let dragged = selected.map { original[$0] }
                let remaining = original.enumerated().filter { !source.contains($0.offset) }.map(\.element)
                for destination in 0...count {
                    let insertionIndex = destination - selected.filter { $0 < destination }.count
                    let expected =
                        Array(remaining.prefix(insertionIndex))
                        + dragged + Array(remaining.dropFirst(insertionIndex))
                    let plan = try #require(
                        PlaylistReorderPlan(
                            entryIDs: original, fromOffsets: source, toOffset: destination
                        ))
                    #expect(plan.entryIDs == expected)
                    #expect(try applying(plan.moves, to: original) == expected)
                    #expect(plan.moves.count == (expected == original ? 0 : selected.count))
                    #expect(Set(plan.moves.map(\.entryID)) == (expected == original ? [] : Set(dragged)))
                    for move in plan.moves {
                        #expect(expected[move.destinationIndex] == move.entryID)
                    }
                }
            }
        }
    }

    private func expectMove(
        _ original: [String], source: IndexSet, destination: Int,
        expected: [String], moves: [PlaylistReorderPlan.Move]
    ) throws {
        let plan = try #require(
            PlaylistReorderPlan(
                entryIDs: original, fromOffsets: source, toOffset: destination
            ))
        #expect(plan.entryIDs == expected)
        #expect(plan.moves == moves)
        #expect(try applying(plan.moves, to: original) == expected)
    }

    private func applying(_ moves: [PlaylistReorderPlan.Move], to original: [String]) throws -> [String] {
        var serverEntries = original
        for move in moves {
            let current = try #require(serverEntries.firstIndex(of: move.entryID))
            let entry = serverEntries.remove(at: current)
            try #require((0...serverEntries.count).contains(move.destinationIndex))
            serverEntries.insert(entry, at: move.destinationIndex)
        }
        return serverEntries
    }
}
