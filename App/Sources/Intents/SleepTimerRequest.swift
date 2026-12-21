import Foundation

/// What a sleep timer shortcut asks for, read from its parameters before the player is touched.
enum SleepTimerRequest: Equatable, Sendable {
    case minutes(Int)
    case endOfSong
    case endOfAlbum

    /// The longest length the sleep timer sheet's wheel sets (23 hours 59 minutes), so a shortcut never starts a
    /// timer the sheet couldn't have.
    static let longestMinutes = 23 * 60 + 59

    /// A timer of about this many minutes. Shortcuts can pass any number, including one from a calculation: under a
    /// minute starts the shortest timer rather than doing nothing, and past the wheel's end its longest.
    static func length(minutes: Int) -> SleepTimerRequest {
        .minutes(min(max(minutes, 1), longestMinutes))
    }
}
