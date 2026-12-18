import Foundation

/// Converts a SwiftUI-style playlist drag into sequential server entry moves.
///
/// Entry IDs identify playlist occurrences, so multiple entries may contain the same song.
/// Construction takes O(n + k) time and O(n + k) space for n entries and k dragged entries.
public struct PlaylistReorderPlan: Equatable, Sendable {
    /// A server move that removes an entry and inserts it at its zero-based destination index.
    public struct Move: Equatable, Sendable {
        /// The playlist occurrence to move.
        public let entryID: String
        /// Its final zero-based server position.
        public let destinationIndex: Int

        /// Creates a move for one playlist occurrence.
        public init(entryID: String, destinationIndex: Int) {
            self.entryID = entryID
            self.destinationIndex = destinationIndex
        }
    }

    /// The complete entry order after applying the drag.
    public let entryIDs: [String]

    /// Moves in execution order, with each destination expressed as a final server index.
    ///
    /// Execute these sequentially. A changed order has exactly one move per dragged entry,
    /// including entries that already occupy their destination. An unchanged order has no moves.
    public let moves: [Move]

    /// Plans a drag using the original offsets and the destination before removing dragged entries.
    ///
    /// The destination may equal the entry count to append. Returns `nil` for duplicate entry IDs,
    /// out-of-bounds source offsets, or a destination outside `0...entryIDs.count`.
    /// An empty source is a valid no-op.
    public init?(entryIDs original: [String], fromOffsets source: IndexSet, toOffset destination: Int) {
        guard (0...original.count).contains(destination),
            source.allSatisfy({ original.indices.contains($0) }),
            Set(original).count == original.count
        else { return nil }

        let draggedIDs = source.map { original[$0] }
        let beforeDestination = source.count(in: 0..<destination)
        let insertionIndex = destination - beforeDestination
        var remainingIDs: [String] = []
        remainingIDs.reserveCapacity(original.count - source.count)
        var sourceIterator = source.makeIterator()
        var nextSourceIndex = sourceIterator.next()
        for (index, id) in original.enumerated() {
            if nextSourceIndex == index {
                nextSourceIndex = sourceIterator.next()
            } else {
                remainingIDs.append(id)
            }
        }

        var reorderedIDs: [String] = []
        reorderedIDs.reserveCapacity(original.count)
        reorderedIDs.append(contentsOf: remainingIDs.prefix(insertionIndex))
        reorderedIDs.append(contentsOf: draggedIDs)
        reorderedIDs.append(contentsOf: remainingIDs.dropFirst(insertionIndex))
        entryIDs = reorderedIDs

        guard reorderedIDs != original else {
            moves = []
            return
        }

        var plannedMoves: [Move] = []
        plannedMoves.reserveCapacity(source.count)
        // Place entries moving down from last to first, so later removals preserve their indices.
        for index in (0..<beforeDestination).reversed() {
            plannedMoves.append(Move(entryID: draggedIDs[index], destinationIndex: insertionIndex + index))
        }
        // Entries at or beyond the original destination move up, and must be placed first to last.
        for index in beforeDestination..<draggedIDs.count {
            plannedMoves.append(Move(entryID: draggedIDs[index], destinationIndex: insertionIndex + index))
        }
        moves = plannedMoves
    }
}
