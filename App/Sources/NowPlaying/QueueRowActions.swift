import Foundation
import PlaybackEngine

/// What a queue row's swipes offer. A song that is going to play by itself (the rest of the album or playlist, or
/// Autoplay) can be added to the listener's own queue, at its end; one already there is moved by dragging. The
/// queue has this one action everywhere; it was Play Next and Play Last.
struct QueueRowActions: Equatable, Sendable {
    enum Swipe: Equatable, Sendable {
        case addToQueue
        case remove
    }

    let addToQueue: QueueListOrder.Move?
    let canRemove: Bool

    static let empty = QueueRowActions(addToQueue: nil, canRemove: false)

    private init(addToQueue: QueueListOrder.Move?, canRemove: Bool) {
        self.addToQueue = addToQueue
        self.canRemove = canRemove
    }

    /// History, the playing song and Autoplay rows while Autoplay is off are not editable and get nothing.
    init(entryID: UUID, isEditable: Bool, playingNext: [UUID], continuePlaying: [UUID]) {
        guard isEditable else {
            self = .empty
            return
        }
        addToQueue =
            playingNext.contains(entryID)
            ? nil : QueueListOrder.Move(entryID: entryID, section: .playingNext, index: playingNext.count)
        canRemove = true
    }

    /// The finger moving right.
    var leadingSwipes: [Swipe] { addToQueue == nil ? [] : [.addToQueue] }

    /// The finger moving left; a full swipe removes.
    var trailingSwipes: [Swipe] { canRemove ? [.remove] : [] }
}
