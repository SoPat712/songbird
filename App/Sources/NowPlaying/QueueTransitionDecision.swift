import Foundation
import PlaybackEngine

struct QueueTransitionDecision: Equatable, Sendable {
    enum Direction: Equatable, Sendable {
        case forward, backward, crossfade
    }

    let direction: Direction
    let rowID: UUID?

    static let crossfade = Self(direction: .crossfade, rowID: nil)

    init(from previous: PlayQueue, to next: PlayQueue) {
        guard previous.context == next.context,
            previous.isShuffled == next.isShuffled,
            let departing = previous.current,
            let arriving = next.current,
            departing.id != arriving.id
        else {
            self = .crossfade
            return
        }

        switch previous.transition(to: next) {
        case .forward(let entryID, _)
        where next.history.last?.id == departing.id
            && next.history.dropLast().last?.id == previous.history.last?.id:
            // Starting another context can preserve Playing Next, so its head alone is not enough.
            self.init(direction: .forward, rowID: entryID)
        case .backward(let entryID, _)
        where Self.firstUpcomingID(in: next) == departing.id
            // The song came from the end of the history, or from the context, which leaves the history alone.
            && (next.history.map(\.id) == previous.history.dropLast().map(\.id)
                || next.history.map(\.id) == previous.history.map(\.id)):
            self.init(direction: .backward, rowID: entryID)
        default:
            self = .crossfade
        }
    }

    private init(direction: Direction, rowID: UUID?) {
        self.direction = direction
        self.rowID = rowID
    }

    private static func firstUpcomingID(in queue: PlayQueue) -> UUID? {
        queue.playingNext.first?.id ?? queue.continuePlaying.first?.id ?? queue.autoplay.first?.id
    }
}
