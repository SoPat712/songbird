import Foundation
import PlaybackEngine

/// One part of the car's Up Next list, in the phone's queue order.
public struct CarPlayUpNextSection: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case playingNext, continuePlaying, autoplay
    }

    public let kind: Kind
    public let entries: [QueueEntry]

    public init(kind: Kind, entries: [QueueEntry]) {
        self.kind = kind
        self.entries = entries
    }
}

public enum CarPlayUpNext {
    /// Playing Next, then the rest of the context, then Autoplay, fitted to the car's limits.
    public static func sections(
        _ queue: PlayQueue, maximumItemCount: Int, maximumSectionCount: Int
    ) -> [CarPlayUpNextSection] {
        let lists: [(CarPlayUpNextSection.Kind, [QueueEntry])] = [
            (.playingNext, queue.playingNext), (.continuePlaying, queue.continuePlaying), (.autoplay, queue.autoplay),
        ]
        let counts = CarPlayPaging.fit(
            lists.map(\.1.count), maximumItemCount: maximumItemCount, maximumSectionCount: maximumSectionCount
        )
        return zip(lists, counts).compactMap { list, count in
            count > 0 ? CarPlayUpNextSection(kind: list.0, entries: Array(list.1.prefix(count))) : nil
        }
    }
}
