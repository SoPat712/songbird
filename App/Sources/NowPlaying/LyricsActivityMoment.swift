import Foundation
import LyricsKit
import SongbirdModels

/// What the lyric on the Lock Screen and in the Dynamic Island shows at a moment of the song
/// (`LyricsActivityBridge`): the same lines, hand-offs and breaks as the mini player's lyric rows.
struct LyricsActivityMoment: Equatable, Sendable {
    /// The line being sung, or nil.
    var line: String?
    /// The line after it, or the dots when a break comes first, or in a break the line to come.
    var next: String?
    /// The line in the listener's language, while lyrics are translated.
    var translation: String?
    /// An intro or a break between lines: dots stand in for the line.
    var isBreak: Bool

    /// No line to show: before lyrics load, for a song without timed lyrics, and after the last line.
    static let song = LyricsActivityMoment(line: nil, next: nil, isBreak: false)

    /// The moment at a song position.
    ///
    /// - Parameter translations: The translated lines, by the line's id.
    static func at(
        _ position: TimeInterval, in timeline: MiniPlayerLyricsTimeline?, translations: [Int: String] = [:]
    ) -> LyricsActivityMoment {
        guard let timeline, position.isFinite else { return .song }
        if let lines = timeline.lines(at: position) {
            let next = timeline.breakFollows(lines.current) ? LyricsActivityText.breakMark : lines.next?.text
            return LyricsActivityMoment(
                line: lines.current.text, next: next, translation: translations[lines.current.id], isBreak: false)
        }
        if let gap = timeline.gap(at: position) {
            return LyricsActivityMoment(line: nil, next: gap.next.text, isBreak: true)
        }
        return .song
    }

    /// When what shows next changes after `position`, in song time, or nil when it won't change again. A boundary
    /// that changes nothing (a line's end inside a short gap that hands over early) is passed by.
    static func nextChange(after position: TimeInterval, in timeline: MiniPlayerLyricsTimeline?) -> TimeInterval? {
        guard let timeline, position.isFinite else { return nil }
        let now = at(position, in: timeline)
        let boundaries = timeline.boundaries
        // The first boundary after the position, found by halving: a long song has a few hundred.
        var low = 0
        var high = boundaries.count
        while low < high {
            let middle = (low + high) / 2
            if boundaries[middle] > position + epsilon { high = middle } else { low = middle + 1 }
        }
        for boundary in boundaries[low...] where at(boundary + epsilon, in: timeline) != now {
            return boundary
        }
        return nil
    }

    /// A boundary is read just past itself: at its exact time the selection can still be the earlier line's.
    static let epsilon: TimeInterval = 0.001
}

/// What the Lock Screen's lyric shows now, when the app wakes to change it, and how long it may stay before it counts
/// as stale (the app ended meanwhile), from the player's position: the bridge's timing, apart from ActivityKit, so it
/// can be tested.
struct LyricsActivityPlan: Equatable, Sendable {
    /// A change is read this much early, for the moment an update takes to reach the Lock Screen.
    static let lead: TimeInterval = 0.15
    /// Paused this long, the lyric counts as stale (the song only) and then goes.
    static let pausedLimit: TimeInterval = 10 * 60
    /// A playing lyric counts as stale this long after its next change was due: the app was ended meanwhile.
    static let staleGrace: TimeInterval = 30
    /// Never wakes sooner than this, however close the next change.
    static let shortestWait: TimeInterval = 0.05
    /// Stale after this long with nothing to go by (no lyrics, no length).
    static let unknownLength: TimeInterval = 600

    var moment: LyricsActivityMoment
    /// Seconds from now until the lyric counts as stale.
    var staleAfter: TimeInterval
    /// Seconds from now until the next change, or nil when nothing will change (paused, no timed lyrics, the end).
    var wakeIn: TimeInterval?

    /// - Parameters:
    ///   - position: The song position heard now, in lyrics time.
    ///   - rate: The playback rate; anything not a positive number counts as 1.
    ///   - duration: The song's length, if known.
    static func make(
        position: TimeInterval, isPlaying: Bool, rate: Double, duration: TimeInterval?,
        timeline: MiniPlayerLyricsTimeline?, translations: [Int: String] = [:]
    ) -> LyricsActivityPlan {
        let rate = rate.isFinite && rate > 0 ? rate : 1
        let position = position.isFinite ? max(0, position) : 0
        guard isPlaying else {
            return LyricsActivityPlan(
                moment: LyricsActivityMoment.at(position, in: timeline, translations: translations),
                staleAfter: pausedLimit, wakeIn: nil
            )
        }
        let reading = position + lead
        let change = LyricsActivityMoment.nextChange(after: reading, in: timeline)
        let untilChange = change.map { max(0, $0 - reading) / rate }
        let untilEnd = duration.flatMap { $0.isFinite ? max(0, $0 - position) / rate : nil }
        return LyricsActivityPlan(
            moment: LyricsActivityMoment.at(reading, in: timeline, translations: translations),
            staleAfter: (untilChange ?? untilEnd ?? unknownLength) + staleGrace,
            wakeIn: change.map { max(shortestWait, ($0 + LyricsActivityMoment.epsilon * 10 - reading) / rate) }
        )
    }
}
