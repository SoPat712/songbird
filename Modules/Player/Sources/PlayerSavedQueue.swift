import SongbirdModels
import Foundation
import PlaybackEngine

struct PlayerSavedQueue: Codable, Sendable {
    var queue: PlayQueue
    var position: TimeInterval
    var contextTracks: [PlayableTrack]
    var hasEnded: Bool
}
