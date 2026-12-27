import Foundation

/// Whether a song is in its last seconds, for the card that says what plays next.
///
/// A song can run longer than the length it was given: one streamed without a known length has the server's, in whole
/// seconds. Its position then stands at that length until the song really ends, up to a second later. The card left in
/// that second, and the coming song's colors had no card to spread out of. Once near its end, a song stays so until
/// another one plays or it is moved back.
struct SongEndWatch: Equatable {
    /// The last seconds.
    private(set) var isNear = false
    /// A little before them, when the coming song's colors are made ready.
    private(set) var isAlmostNear = false

    /// The last seconds begin this long before the end, or with the last quarter of a song too short for that.
    static func leadTime(of duration: TimeInterval) -> TimeInterval { min(15, duration / 4) }
    static let headStart: TimeInterval = 5

    mutating func update(position: TimeInterval, duration: TimeInterval?) {
        guard let duration, duration.isFinite, duration > 0 else {
            self = SongEndWatch()
            return
        }
        let remaining = duration - position
        let lead = Self.leadTime(of: duration)
        // Nothing left at the first look isn't an end being reached: just after a change the clock can still stand
        // where the song before ended.
        isNear = remaining <= lead && (remaining > 0 || isNear)
        isAlmostNear = remaining <= lead + Self.headStart && (remaining > 0 || isAlmostNear)
    }

    mutating func songChanged() { self = SongEndWatch() }
}
