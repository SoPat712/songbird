import Foundation
import PlaybackEngine
import SongbirdModels

/// A queue that was played before the current one, as a list of them shows it. Its songs are read only when it is
/// brought back.
public struct EarlierQueue: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    /// The album, playlist or other list it was started from; nil for songs queued one by one.
    public let context: QueueContext?
    /// The songs the listener asked for, without the ones Autoplay found.
    public let songCount: Int
    /// The song it stopped at.
    public let track: PlayableTrack
    public let stoppedAt: Date

    public init(id: UUID = UUID(), context: QueueContext?, songCount: Int, track: PlayableTrack, stoppedAt: Date) {
        self.id = id
        self.context = context
        self.songCount = songCount
        self.track = track
        self.stoppedAt = stoppedAt
    }

    /// Nil for a queue not worth keeping: a single song, and what Clear left of one it has kept already.
    init?(_ saved: PlayerSavedQueue, id: UUID) {
        let queue = saved.queue
        let songCount = queue.chosenCount
        guard let current = queue.current, songCount > 1 else { return nil }
        if saved.clearedAs != nil, queue.playingNext.isEmpty, queue.continuePlaying.isEmpty { return nil }
        self.init(
            // A song picked from a search with others queued after it isn't "from" the words searched for.
            id: id, context: saved.contextTracks.count > 1 ? queue.context : nil, songCount: songCount,
            track: current.track, stoppedAt: saved.heardAt ?? .now)
    }

    /// The same for two queues started from one list, of which only the later one is kept.
    var source: String? {
        guard let context else { return nil }
        switch context.kind {
        // Each start of the library's songs has an id of its own.
        case .songs, .search: return "\(context.kind.rawValue):\(context.title)"
        case .album, .playlist, .artist, .mix: return "\(context.kind.rawValue):\(context.id ?? context.title)"
        }
    }
}
