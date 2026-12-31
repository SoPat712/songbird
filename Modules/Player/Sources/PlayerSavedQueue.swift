import Foundation
import PlaybackEngine
import SongbirdModels

struct PlayerSavedQueue: Codable, Sendable {
    var queue: PlayQueue
    var position: TimeInterval
    var contextTracks: [PlayableTrack]
    var hasEnded: Bool
    /// The earlier queue that holds this one as it was before Clear.
    var clearedAs: UUID? = nil
    /// When it last played.
    var heardAt: Date? = nil
}
