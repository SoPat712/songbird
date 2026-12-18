import Foundation

/// Presentation choices shared by the lyric rows and their exact-clock renderer.
public enum LyricsStyle: String, Sendable {
    /// The earlier appearance (swelling, glowing words), kept for comparison by a debug launch argument.
    case standard
    /// The shipping appearance: one feathered sweep, dim additive inactive lines.
    case soft

    /// Reads the launch configuration once; release builds always use the soft appearance.
    public static let current: LyricsStyle = {
        #if DEBUG
        return launchStyle(arguments: ProcessInfo.processInfo.arguments)
        #else
        return .soft
        #endif
    }()

    #if DEBUG
    /// Resolves `-SongbirdLyricStyle standard`, falling back to the shipping appearance.
    public static func launchStyle(arguments: [String]) -> LyricsStyle {
        guard let index = arguments.firstIndex(of: "-SongbirdLyricStyle"),
            arguments.indices.contains(index + 1), arguments[index + 1] == "standard"
        else { return .soft }
        return .standard
    }
    #endif

    /// Opacity of inactive lead lines in the standard appearance.
    public static let inactiveOpacity = 0.5
    /// Opacity of inactive lines in the soft appearance.
    public static let softInactiveOpacity = 0.22
    /// Opacity of fully sung text in the soft appearance.
    public static let softActiveOpacity = 0.85
    /// Unsung text relative to fully sung text in the soft appearance.
    public static let softUnsungOpacity = 0.4
    /// Inactive size relative to the active size while playing.
    public static let softInactiveScale = 0.97
    /// Duration of the soft appearance's activation cross-fade.
    public static let softFadeIn: TimeInterval = 0.3
    /// Duration of the soft appearance's deactivation cross-fade.
    public static let softFadeOut: TimeInterval = 0.45
    /// Response of the soft appearance's line-size spring.
    public static let softSizeResponse: TimeInterval = 0.89
    /// Damping of the soft appearance's line-size spring.
    public static let softSizeDamping = 0.88
    /// Width of the soft sweep's feather, relative to the font size.
    public static let softSweepEdge = 0.6
    /// A small centered window softens uneven word boundaries without shifting the lyric clock.
    public static let softSweepSmoothing: TimeInterval = 0.12
}

/// One word's timing and advance along the unwrapped logical lyric line.
public struct LyricsSweepSegment: Sendable {
    /// Start on the exact playback clock.
    public let start: TimeInterval
    /// End on the exact playback clock.
    public let end: TimeInterval
    /// Horizontal advance to this word, including earlier wrapped text.
    public let lowerBound: Double
    /// Horizontal advance through this word.
    public let upperBound: Double
    /// Whether the sweep follows the existing held-note ease-out.
    public let isHeld: Bool

    /// Creates a measured word in reading order.
    public init(start: TimeInterval, end: TimeInterval, lowerBound: Double, upperBound: Double, isHeld: Bool = false) {
        self.start = start
        self.end = end
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.isHeld = isHeld
    }
}

/// Exact-clock curves for the soft appearance.
public enum LyricsSoftMotion {
    /// The words as the sweep shows them. Original lyrics and saved offsets remain intact; onsets, overlaps and
    /// pauses pass through. Unusably short or duplicated intervals are repaired: equal timestamps are distributed
    /// by text length, and collapsed words borrow at most 320 ms of nearby room, never past the next distinct
    /// onset. A word then runs on to the next word's onset when the gap between them is shorter than `runOnGap`.
    /// This is a visual estimate, not audio alignment.
    public static func presentationWords(in line: LyricLine, end lineEnd: TimeInterval? = nil) -> [LyricWord] {
        var words = line.words
        var index = 0
        while index < words.count {
            let original = line.words[index]
            guard original.start.isFinite, original.end.isFinite else {
                index += 1
                continue
            }
            var limit = index + 1
            while limit < words.count,
                line.words[limit].start == original.start, line.words[limit].end == original.end
            {
                limit += 1
            }
            let nextStart = limit < words.count ? line.words[limit].start : nil
            let boundary = [nextStart, lineEnd ?? line.end].compactMap { $0 }
                .filter { $0.isFinite && $0 > original.start + 0.001 }.min()
            let count = limit - index
            let duration = max(0, original.end - original.start)
            if count > 1 || duration < 0.08 {
                let weights = (index..<limit).map {
                    Double(max(1, line.words[$0].text.filter { !$0.isWhitespace }.count))
                }
                let total = weights.reduce(0, +)
                // A short group needs enough time for its individual words, but no invented long hold.
                let estimate = min(count > 1 ? 0.6 : 0.32, max(0.18, total * 0.045))
                var finish = original.start + (duration >= 0.08 ? duration : estimate)
                if let boundary { finish = min(finish, boundary) }
                let span = max(0, finish - original.start)
                var cursor = original.start
                for (offset, wordIndex) in (index..<limit).enumerated() {
                    let next = offset == count - 1 ? finish : cursor + span * weights[offset] / total
                    words[wordIndex].start = cursor
                    words[wordIndex].end = max(cursor, next)
                    cursor = next
                }
            }
            index = limit
        }
        // Some sources time a word as a short burst (12 to 300 ms) and leave a gap before the next one. Swept as
        // written, the edge races through each word and then waits, which reads as jitter (on
        // one song the edge stood still for a third of every line). Sung words run into each other, so the sweep
        // carries on to the next onset; a real pause still stops it.
        guard !usesWordEdges else { return words }
        for index in words.indices.dropLast() {
            let gap = words[index + 1].start - words[index].end
            if gap > 0, gap < runOnGap { words[index].end = words[index + 1].start }
        }
        return words
    }

    /// A word's sweep runs on to the next onset across a gap shorter than this. On the song that showed the
    /// jitter the gaps ran from 25 to 450 ms with no break in the singing; a rest inside a line is longer.
    public static let runOnGap: TimeInterval = 0.5

    #if DEBUG
    /// `-SongbirdDebugWordEdges`: the sweep as it was before the line's one edge (each word its own edge, the
    /// source's gaps kept), to compare the two on video.
    public static let usesWordEdges = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugWordEdges")
    #else
    public static let usesWordEdges = false
    #endif

    /// The soft edge for one word in unwrapped text coordinates. With no smoothing it follows the exact
    /// source timestamps. A centered average softens its start/end by at most half the smoothing window;
    /// words stay independent, including overlaps, and seeking never carries progress from an old frame.
    public static func sourceMask(
        at position: TimeInterval, segment: LyricsSweepSegment, edgeWidth: Double, smoothing: TimeInterval = 0
    ) -> ClosedRange<Double> {
        guard segment.lowerBound.isFinite, segment.upperBound.isFinite,
            segment.upperBound >= segment.lowerBound
        else { return -1...0 }
        let width = segment.upperBound - segment.lowerBound
        let feather = min(max(0.5, width), edgeWidth.isFinite ? max(0.5, edgeWidth) : 0.5)
        let unlit = (segment.lowerBound - feather)...segment.lowerBound
        guard position.isFinite, segment.start.isFinite, segment.end.isFinite,
            segment.end >= segment.start
        else { return unlit }
        let window = smoothing.isFinite ? min(0.3, max(0, smoothing)) : 0
        let half = window / 2
        guard position >= segment.start - half else { return unlit }
        let duration = segment.end - segment.start
        let progress: Double
        if position >= segment.end + half {
            progress = 1
        } else if window > 0 {
            // Integrate a clamped linear ramp exactly: no per-frame samples, allocation or smoothing state.
            func integral(_ time: Double) -> Double {
                guard time > 0 else { return 0 }
                guard duration > 0, time < duration else { return time - duration / 2 }
                return time * time / (2 * duration)
            }
            let elapsed = position - segment.start
            progress = min(1, max(0, (integral(elapsed + half) - integral(elapsed - half)) / window))
        } else {
            progress = duration > 0 ? min(1, (position - segment.start) / duration) : 1
        }
        let left = segment.lowerBound - feather + (width + feather) * progress
        return left...(left + feather)
    }

    /// One soft edge for the whole line, in unwrapped text coordinates (the per-word edges lit each
    /// word late and changed speed at every word, which read as jitter; the older single edge ran a whole feather
    /// and 60 ms ahead, which read as too early). The edge follows the words' own timestamps with no lead and is
    /// centered on the sung position: a word's first letters are half lit as it starts and its last letters as it
    /// ends. `smoothing` averages its speed over a centered window, so it eases from one word's pace to the next. In
    /// a real pause the finished word settles fully lit and the feather stays off the next word until just before
    /// it is sung; after the last word the feather runs out, leaving the line fully lit. A pure function of the
    /// clock, so seeking needs no state.
    public static func lineMask(
        at position: TimeInterval, segments: [LyricsSweepSegment], lineWidth: Double, edgeWidth: Double,
        smoothing: TimeInterval = 0
    ) -> ClosedRange<Double> {
        let feather = edgeWidth.isFinite ? max(0.5, edgeWidth) : 0.5
        guard position.isFinite, lineWidth.isFinite, lineWidth >= 0, !segments.isEmpty else { return -feather...0 }
        let window = smoothing.isFinite ? min(0.3, max(0, smoothing)) : 0
        let edge =
            window > 0
            ? smoothedBrightEdge(
                at: position, segments: segments, lineWidth: lineWidth, edgeWidth: feather, window: window)
            : brightEdge(at: position, segments: segments, lineWidth: lineWidth, edgeWidth: feather)
        var shift = feather / 2
        var limit = Double.infinity
        for (segment, next) in zip(segments, segments.dropFirst())
        where position < next.start && next.start - segment.end >= pauseLength {
            let approach = fraction(position, from: next.start - pauseApproach, to: next.start)
            let opening = approach * approach * (3 - 2 * approach)
            if position >= segment.end {
                let settled = fraction(position, from: segment.end, to: segment.end + lineMaskSettle)
                shift = feather / 2 * max(1 - settled, opening)
            }
            limit = next.lowerBound + feather / 2 * opening
            break
        }
        let lineEnd = segments.map(\.end).max() ?? 0
        shift *= 1 - fraction(position, from: lineEnd, to: lineEnd + lineMaskSettle)
        let left = edge - shift
        return left...max(left + 0.5, min(left + feather, limit))
    }

    /// How long the centered feather takes to move off a finished word, in a pause and at the line's end.
    public static let lineMaskSettle: TimeInterval = 0.12

    /// Finds a run's word by measured position, including words split across wrapped rows. Segment geometry
    /// is ordered even when source timestamps overlap. Called once per run when the layer model is built.
    public static func sourceSegment(at advance: Double, segments: [LyricsSweepSegment]) -> LyricsSweepSegment? {
        guard advance.isFinite, !segments.isEmpty else { return nil }
        var low = 0
        var high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].upperBound <= advance { low = middle + 1 } else { high = middle }
        }
        return segments[min(low, segments.count - 1)]
    }

    /// Ordinary words rise five percent of an em over at least one second, without scale or glow.
    public static func wordHeight(start: TimeInterval, end: TimeInterval, at position: TimeInterval) -> Double {
        guard start.isFinite, end.isFinite, position.isFinite, end >= start else { return 0 }
        let progress = min(1, max(0, (position - start) / max(1, end - start)))
        return -0.05 * (1 - pow(1 - progress, 3))
    }

    /// How long before a word the edge leaves the word before it to cross the space. In a longer pause it
    /// waits at the finished word, so the feather running ahead doesn't light the next word long before it's sung.
    public static let pauseApproach: TimeInterval = 0.2

    /// Where the fully lit side of the sweep sits, moving across all words and wraps, including the spaces
    /// between words. Each word's first letters are fully lit at its start and its last at its end; the
    /// feather (`edgeWidth` wide) runs ahead of this edge, so a word starts to glow just before it is sung.
    /// Before the first word the feather slides in over `preroll` seconds instead of popping in.
    public static func brightEdge(
        at position: TimeInterval, segments: [LyricsSweepSegment], lineWidth: Double, edgeWidth: Double,
        preroll: TimeInterval = 0.12
    ) -> Double {
        guard position.isFinite, lineWidth.isFinite, lineWidth >= 0, edgeWidth.isFinite, edgeWidth > 0,
            let first = segments.first, let last = segments.last
        else { return 0 }
        guard position >= first.start else {
            guard preroll > 0, position > first.start - preroll else { return -edgeWidth }
            return -edgeWidth * (first.start - position) / preroll
        }
        guard position < last.end else { return lineWidth }
        var previousTime = first.start
        var previousOffset = 0.0
        for (index, segment) in segments.enumerated() {
            let lower = index == 0 ? 0 : segment.lowerBound
            let upper = index == segments.count - 1 ? lineWidth : segment.upperBound
            if position < segment.start {
                let progress = fraction(
                    position, from: max(previousTime, segment.start - pauseApproach), to: segment.start)
                return previousOffset + (lower - previousOffset) * progress
            }
            if position < segment.end {
                let progress = fraction(position, from: segment.start, to: segment.end)
                let eased = segment.isHeld ? sin(progress * .pi / 2) : progress
                return lower + (upper - lower) * eased
            }
            previousTime = segment.end
            previousOffset = upper
        }
        return lineWidth
    }

    /// Gaps at least this long count as the singer pausing.
    public static let pauseLength: TimeInterval = 0.3

    /// Where the feather must stop before a real pause: the start of the next word, so the edge waiting at the
    /// finished word doesn't light 15–20% of the next one before it's sung. `opening` runs from 0 to
    /// 1 over the last `pauseApproach` before that word, when the feather may lead again; it reaches 1 as the word
    /// starts, so the feather never jumps. The bound holds from before the pause, where the feather is still well
    /// behind it, so it only stops the feather once the feather gets there. Nil when no pause lies ahead; words sung
    /// back to back keep the feather running a little ahead.
    public static func featherLimit(
        at position: TimeInterval, segments: [LyricsSweepSegment]
    ) -> (bound: Double, opening: Double)? {
        guard position.isFinite else { return nil }
        for (segment, next) in zip(segments, segments.dropFirst())
        where position < next.start && next.start - segment.end >= pauseLength {
            let progress = fraction(position, from: next.start - pauseApproach, to: next.start)
            return (next.lowerBound, progress * progress * (3 - 2 * progress))
        }
        return nil
    }

    /// `brightEdge` averaged over `window` seconds centred on `position`. Words are sung at different
    /// speeds, and jumping between them at each word's start shows every small timing error; averaged,
    /// the sweep eases from one speed to the next and is unchanged wherever the speed is steady. Still a
    /// pure function of the clock, so seeking needs no state.
    public static func smoothedBrightEdge(
        at position: TimeInterval, segments: [LyricsSweepSegment], lineWidth: Double, edgeWidth: Double,
        preroll: TimeInterval = 0.12, window: TimeInterval
    ) -> Double {
        guard window.isFinite, window > 0, position.isFinite, lineWidth.isFinite, lineWidth >= 0,
            edgeWidth.isFinite, edgeWidth > 0, !segments.isEmpty
        else {
            return brightEdge(
                at: position, segments: segments, lineWidth: lineWidth, edgeWidth: edgeWidth, preroll: preroll)
        }
        let start = segments[0].start - max(0, preroll)
        let end = segments.map(\.end).max() ?? start
        if position + window / 2 <= start { return -edgeWidth }
        if position - window / 2 >= end { return lineWidth }
        let later = integral(
            to: position + window / 2, segments: segments, lineWidth: lineWidth, edgeWidth: edgeWidth, preroll: preroll)
        let earlier = integral(
            to: position - window / 2, segments: segments, lineWidth: lineWidth, edgeWidth: edgeWidth, preroll: preroll)
        return min(lineWidth, max(-edgeWidth, (later - earlier) / window))
    }

    /// The bright edge's path integrated from the start of the preroll to `time`; the same stretches as
    /// `brightEdge`, with overlapping words clamped so time only runs forward.
    private static func integral(
        to time: Double, segments: [LyricsSweepSegment], lineWidth: Double, edgeWidth: Double, preroll: TimeInterval
    ) -> Double {
        guard let first = segments.first else { return 0 }
        var stretchStart = first.start - max(0, preroll)
        var offset = -edgeWidth
        guard time > stretchStart else { return offset * (time - stretchStart) }
        var total = 0.0
        // Adds the stretch from the previous one's end to `end`, arriving at `target`; true once `time` is inside it.
        func reaches(_ end: Double, at target: Double, isHeld: Bool = false) -> Bool {
            let end = max(end, stretchStart)
            let duration = end - stretchStart
            let elapsed = min(time, end) - stretchStart
            if duration > 0 {
                let change = target - offset
                let swept =
                    isHeld
                    ? change * 2 * duration / .pi * (1 - cos(.pi * elapsed / (2 * duration)))
                    : change * elapsed * elapsed / (2 * duration)
                total += offset * elapsed + swept
            }
            stretchStart = end
            offset = target
            return time <= end
        }
        if reaches(first.start, at: 0) { return total }
        for (index, segment) in segments.enumerated() {
            let lower = index == 0 ? 0 : segment.lowerBound
            let upper = index == segments.count - 1 ? lineWidth : segment.upperBound
            // In a pause the edge holds at the finished word, then crosses the space (`pauseApproach`).
            if reaches(segment.start - pauseApproach, at: offset) || reaches(segment.start, at: lower)
                || reaches(segment.end, at: upper, isHeld: segment.isHeld)
            {
                return total
            }
        }
        return total + lineWidth * (time - stretchStart)
    }

    private static func fraction(_ position: Double, from start: Double, to end: Double) -> Double {
        guard end > start else { return 1 }
        return min(1, max(0, (position - start) / (end - start)))
    }
}
