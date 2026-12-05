import Foundation
import PlaybackEngine

public extension PlayerController {
    /// Removes an upcoming occurrence and refreshes the engine's following song.
    func remove(_ entryID: UUID) {
        remove(Set([entryID]))
    }

    /// Moves an occurrence within or between the editable upcoming sections.
    func move(entryID: UUID, to section: PlayQueue.Section, at index: Int) {
        move(entryID, to: section, at: index)
    }

    /// Clears the listener's Playing Next section and refreshes the following song.
    func clearPlayingNext() {
        remove(Set(queue.playingNext.map(\.id)))
    }
}
