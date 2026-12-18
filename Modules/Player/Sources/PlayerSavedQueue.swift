import Foundation
import PlaybackEngine
import SongbirdModels

struct PlayerSavedQueue: Codable, Sendable {
    var queue: PlayQueue
    var position: TimeInterval
    var contextTracks: [PlayableTrack]
    var hasEnded: Bool
}
