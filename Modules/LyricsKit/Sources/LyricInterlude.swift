import Foundation

/// A silent interval displayed immediately before its following lyric line.
public struct LyricInterlude: Hashable, Sendable, Identifiable {
    /// Seconds of silence before the interlude begins appearing.
    public static let appearanceDelay: TimeInterval = 0.5
    /// Seconds used to fade in after the appearance delay.
    public static let appearanceFadeDuration: TimeInterval = 0.25
    /// Seconds reserved for the final swell, collapse, and fade.
    public static let exitDuration: TimeInterval = 1
    /// Seconds spent swelling before the final collapse.
    public static let exitSwellDuration: TimeInterval = 0.3
    /// The largest scale reached by a breath or the exit swell.
    public static let maximumScale: Double = 1.25
    /// The scale reached exactly when the following lyric begins.
    public static let collapsedScale: Double = 0.4

    /// The index into the lyrics array of the line after this gap.
    public let followingLineIndex: Int
    /// The end of the preceding vocals, or zero before the first line.
    public let start: TimeInterval
    /// The start of the following line.
    public let end: TimeInterval
    /// Stable within a set of lyrics, including when seeking back into a gap.
    public var id: Int { followingLineIndex }

    /// Whether the gap is current; the next line owns the exact end boundary.
    public func contains(_ position: TimeInterval) -> Bool {
        position.isFinite && position >= start && position < end
    }

    /// Sequential fill of one of the three dots, from zero to one.
    public func dotProgress(_ index: Int, at position: TimeInterval) -> Double {
        guard (0..<3).contains(index), position.isFinite, duration > 0 else { return 0 }
        return min(1, max(0, (position - start) / duration * 3 - Double(index)))
    }

    /// A dot's lighting, from 0.2 to 0.9, following its third of the entire gap.
    public func dotOpacity(_ index: Int, at position: TimeInterval) -> Double {
        0.2 + 0.7 * dotProgress(index, at: position)
    }

    /// Whole breaths across the gap, preferring six-second periods within four to eight seconds.
    /// A gap shorter than four seconds uses one shorter breath because a four-second cycle cannot fit.
    public var breathingCycleCount: Int {
        guard duration > 0 else { return 0 }
        let preferred = (duration / 6).rounded()
        let minimum = max(1, ceil(duration / 8))
        let maximum = max(1, floor(duration / 4))
        let count = min(maximum, max(minimum, preferred))
        return count >= Double(Int.max) ? Int.max : Int(count)
    }

    /// The duration of each complete breath; gaps shorter than four seconds use their full duration.
    public var breathingPeriod: TimeInterval {
        guard breathingCycleCount > 0 else { return 0 }
        return duration / Double(breathingCycleCount)
    }

    /// A smooth cosine breath from 1 to 1.25, completing whole cycles at the gap's end.
    public func breathingScale(at position: TimeInterval) -> Double {
        guard contains(position), duration > 0 else { return 1 }
        let phase = (position - start) / duration * Double(breathingCycleCount)
        let cycle = phase.truncatingRemainder(dividingBy: 1)
        return 1 + (Self.maximumScale - 1) * (1 - cos(cycle * 2 * .pi)) / 2
    }

    /// The playback-derived scale, including the final swell and collapse; Reduce Motion keeps scale at 1.
    public func displayScale(at position: TimeInterval, reduceMotion: Bool = false) -> Double {
        guard !reduceMotion, position.isFinite, duration > 0 else { return 1 }
        guard position >= start else { return 1 }
        guard position < end else { return Self.collapsedScale }
        let exitStart = max(start, end - Self.exitDuration)
        guard position >= exitStart else { return breathingScale(at: position) }
        let swellEnd = min(end, exitStart + Self.exitSwellDuration)
        if position < swellEnd {
            let initialScale = breathingScale(at: exitStart)
            let progress = Self.smoothProgress((position - exitStart) / (swellEnd - exitStart))
            return initialScale + (Self.maximumScale - initialScale) * progress
        }
        let progress = Self.smoothProgress((position - swellEnd) / (end - swellEnd))
        return Self.maximumScale + (Self.collapsedScale - Self.maximumScale) * progress
    }

    /// A delayed smooth fade in and a final one-second fade out, ending exactly at the next lyric.
    /// This opacity curve is also the complete animation when Reduce Motion is enabled.
    public func displayOpacity(at position: TimeInterval) -> Double {
        guard contains(position), duration > 0 else { return 0 }
        let appearance = Self.smoothProgress((position - start - Self.appearanceDelay) / Self.appearanceFadeDuration)
        let disappearance = Self.smoothProgress((end - position) / Self.exitDuration)
        return appearance * disappearance
    }

    private var duration: TimeInterval {
        let value = end - start
        return start.isFinite && end.isFinite && value.isFinite && value > 0 ? value : 0
    }

    private static func smoothProgress(_ value: Double) -> Double {
        let progress = min(1, max(0, value))
        return (1 - cos(progress * .pi)) / 2
    }

    /// Finds gaps of at least three seconds, accounting for overlapping vocal parts and an opening gap.
    public static func gaps(in lyrics: Lyrics) -> [LyricInterlude] {
        guard lyrics.timing != .plain else { return [] }
        let timed = lyrics.lines.enumerated().filter { _, line in
            guard let start = line.start, start.isFinite, start >= 0 else { return false }
            return !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted {
            let left = $0.element.start ?? 0
            let right = $1.element.start ?? 0
            return left == right ? $0.offset < $1.offset : left < right
        }
        var coveredUntil: TimeInterval = 0
        var gaps: [LyricInterlude] = []
        for (offset, entry) in timed.enumerated() {
            let line = entry.element
            guard let start = line.start else { continue }
            if start - coveredUntil >= 3 {
                gaps.append(LyricInterlude(followingLineIndex: entry.offset, start: coveredUntil, end: start))
            }
            // A parser may extend a line to the next start; word ends preserve the actual silence.
            let wordEnd = line.words.lazy.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(\.end).filter { $0.isFinite && $0 >= start }.max()
            let explicitEnd = line.end.flatMap { $0.isFinite && $0 >= start ? $0 : nil }
            let following = timed.dropFirst(offset + 1).filter { ($0.element.start ?? 0) > start }
            let nextSamePart = following.first { $0.element.part == line.part }?.element.start
            let nextAnyPart = line.part == .background ? following.first?.element.start : nil
            let end = wordEnd ?? explicitEnd ?? nextSamePart ?? nextAnyPart ?? .infinity
            coveredUntil = max(coveredUntil, end)
        }
        return gaps
    }
}
