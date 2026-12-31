import Foundation
import PlaybackEngine

extension PlayerController {
    /// Removes an upcoming occurrence and refreshes the engine's following song.
    public func remove(_ entryID: UUID) {
        remove(Set([entryID]))
    }

    /// Moves an occurrence within or between the editable upcoming sections.
    public func move(entryID: UUID, to section: PlayQueue.Section, at index: Int) {
        move(entryID, to: section, at: index)
    }

    /// Clears the listener's Playing Next section and refreshes the following song.
    public func clearPlayingNext() {
        guard !queue.playingNext.isEmpty else { return }
        keepBeforeClear()
        remove(Set(queue.playingNext.map(\.id)))
    }

    /// Clears one upcoming section. Autoplay has its own switch instead.
    public func clear(_ section: PlayQueue.Section) {
        switch section {
        case .playingNext: clearPlayingNext()
        case .continuePlaying: clearContinuePlaying()
        case .autoplay: break
        }
    }
}
