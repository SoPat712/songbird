import Foundation
import SongbirdModels

/// Orders lyrics versions while preserving their server-assigned provider labels.
public enum LyricsVersionRanking {
    /// Metadata and optional loaded content facts used to rank a lyrics version.
    public struct Candidate: Sendable {
        let id: String
        let format: AllstarrLyricsFormat?
        let preview: String?
        let duration: TimeInterval?
        let hasText: Bool?
        let actualTiming: AllstarrLyricsFormat?
        let lastTimestamp: TimeInterval?
        let rank: Int?
        let score: Double?

        /// Creates ranking facts with optional recording and final timestamp lengths in seconds.
        /// A non-nil `hasText` marks a completed request; empty content and failed requests use `false`.
        /// Loaded timing overrides the advertised format. Omitted facts preserve metadata-only ranking.
        /// A server rank and score order versions only among those with the same text and timing.
        public init(
            id: String, format: AllstarrLyricsFormat?, preview: String?, duration: TimeInterval? = nil,
            hasText: Bool? = nil, actualTiming: AllstarrLyricsFormat? = nil, lastTimestamp: TimeInterval? = nil,
            rank: Int? = nil, score: Double? = nil
        ) {
            self.id = id
            self.format = format
            self.preview = preview
            self.duration = duration
            self.hasText = hasText
            self.actualTiming = actualTiming
            self.lastTimestamp = lastTimestamp
            self.rank = rank
            self.score = score
        }
    }

    /// Keeps the chosen version first. Versions whose lyrics loaded with text follow, then versions still
    /// loading that advertise lyrics, then versions without text; each group runs word-timed, line-timed, plain.
    /// Within a timing, server-ranked versions lead in ascending rank, then higher server scores.
    /// Timed content ending between 60% of the song and five seconds after it then has preferred fit.
    /// Remaining versions use metadata length proximity, including when content facts are unavailable.
    /// Lengths within two seconds of the song tie, and unknown lengths follow known lengths.
    /// When the song length is unknown, known lengths tie. Remaining ties retain input order.
    public static func ordered<Version>(
        _ versions: [Version], chosenId: String?, songDuration: TimeInterval?,
        candidate: (Version) -> Candidate
    ) -> [Version] {
        let songDuration = validDuration(songDuration)
        let ranked = versions.enumerated().map { index, version in
            let source = candidate(version)
            let advertisesLyrics =
                source.format != nil
                || source.preview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let textTier: Int
            switch source.hasText {
            case true?: textTier = 0
            case nil: textTier = advertisesLyrics ? 1 : 2
            case false?: textTier = 2
            }
            let timing: Int
            switch source.actualTiming ?? source.format {
            case .word: timing = 0
            case .line: timing = 1
            case .plain, nil: timing = 2
            }
            let hasContentFit: Bool
            if timing < 2, let songDuration, let lastTimestamp = validDuration(source.lastTimestamp) {
                hasContentFit = lastTimestamp >= songDuration * 0.6 && lastTimestamp <= songDuration + 5
            } else {
                hasContentFit = false
            }
            let difference = validDuration(source.duration).map { duration in
                songDuration.map { abs(duration - $0) } ?? 0
            }
            let rank = Rank(
                isChosen: source.id == chosenId, textTier: textTier, timing: timing,
                serverRank: source.rank, score: source.score.flatMap { $0.isFinite ? $0 : nil },
                hasContentFit: hasContentFit, distance: difference.map { $0 <= 2 ? 0 : $0 } ?? .infinity,
                index: index
            )
            return (version: version, rank: rank)
        }
        return ranked.sorted { Rank.precedes($0.rank, $1.rank) }.map(\.version)
    }

    private struct Rank {
        let isChosen: Bool
        let textTier: Int
        let timing: Int
        let serverRank: Int?
        let score: Double?
        let hasContentFit: Bool
        let distance: Double
        let index: Int

        static func precedes(_ lhs: Rank, _ rhs: Rank) -> Bool {
            if lhs.isChosen != rhs.isChosen { return lhs.isChosen }
            if lhs.textTier != rhs.textTier { return lhs.textTier < rhs.textTier }
            if lhs.timing != rhs.timing { return lhs.timing < rhs.timing }
            switch (lhs.serverRank, rhs.serverRank) {
            case (let left?, let right?) where left != right: return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            switch (lhs.score, rhs.score) {
            case (let left?, let right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if lhs.hasContentFit != rhs.hasContentFit { return lhs.hasContentFit }
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            return lhs.index < rhs.index
        }
    }

    private static func validDuration(_ duration: TimeInterval?) -> TimeInterval? {
        duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}
