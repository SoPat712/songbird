import Foundation
import ServerKit
import SongbirdModels
import Testing

struct LyricsVersionRankingTests {
    @Test func loadedTextAndTimingPrecedeServerRanks() {
        let versions: [RankingVersion] = [
            .init(id: "unranked-word", hasText: true, actualTiming: .word, lastTimestamp: 190),
            .init(id: "rank-two", format: .line, hasText: true, actualTiming: .line, lastTimestamp: 90, rank: 2),
            .init(id: "rank-one", format: .plain, rank: 1),
        ]
        #expect(ordered(versions).map(\.id) == ["unranked-word", "rank-two", "rank-one"])
    }

    /// "Love Lies": lrc.red's word-timed lyrics came after a ranked line version and an empty one.
    @Test func wordTimedLyricsPrecedeRankedLineAndEmptyVersions() {
        let versions: [RankingVersion] = [
            .init(id: "lrclib", format: .line, hasText: true, actualTiming: .line, rank: 1, score: 0.9),
            .init(id: "empty", format: .line, preview: "Love lies", hasText: false, rank: 2, score: 0.8),
            .init(id: "unavailable", format: nil, hasText: false),
            .init(id: "lrcred", format: .word, hasText: true, actualTiming: .word, rank: 3, score: 0.4),
        ]
        #expect(ordered(versions).map(\.id) == ["lrcred", "lrclib", "empty", "unavailable"])
    }

    @Test func serverRanksOrderVersionsWithinTheirTextAndTimingTier() {
        let versions: [RankingVersion] = [
            .init(id: "unranked", duration: 200, hasText: true, actualTiming: .line),
            .init(id: "rank-two", duration: 240, hasText: true, actualTiming: .line, rank: 2),
            .init(id: "rank-one", duration: 260, hasText: true, actualTiming: .line, rank: 1),
            .init(id: "word", duration: 300, hasText: true, actualTiming: .word, rank: 3),
        ]
        #expect(ordered(versions).map(\.id) == ["word", "rank-one", "rank-two", "unranked"])
    }

    @Test func higherServerScoresPrecedeLengthAndContentFit() {
        let versions: [RankingVersion] = [
            .init(id: "unscored", duration: 200, hasText: true, actualTiming: .word, lastTimestamp: 190),
            .init(id: "low", duration: 240, hasText: true, actualTiming: .word, score: 0.4),
            .init(id: "high", duration: 260, hasText: true, actualTiming: .word, score: 0.9),
            .init(id: "invalid", duration: 200, hasText: true, actualTiming: .word, score: .nan),
        ]
        #expect(ordered(versions).map(\.id) == ["high", "low", "unscored", "invalid"])
    }

    @Test func loadedVersionsPrecedeVersionsStillLoading() {
        let versions: [RankingVersion] = [
            .init(id: "loading-word", format: .word, preview: "A line", rank: 1),
            .init(id: "loading-unlabeled", format: nil),
            .init(id: "loaded-plain", format: .plain, hasText: true, actualTiming: .plain, rank: 2),
            .init(id: "failed-word", format: .word, hasText: false, rank: 3),
        ]
        #expect(ordered(versions).map(\.id) == ["loaded-plain", "loading-word", "failed-word", "loading-unlabeled"])
    }

    @Test func chosenVersionPrecedesServerRanks() {
        let versions: [RankingVersion] = [
            .init(id: "rank-one", rank: 1),
            .init(id: "rank-two", rank: 2),
            .init(id: "chosen", format: nil, hasText: false),
        ]
        #expect(ordered(versions, chosenId: "chosen").map(\.id) == ["chosen", "rank-one", "rank-two"])
        #expect(ordered(versions, chosenId: "rank-two").map(\.id) == ["rank-two", "rank-one", "chosen"])
    }

    @Test func serverRanksOrderVersionsStillLoadingWithinTheirAdvertisedTiming() {
        let versions: [RankingVersion] = [
            .init(id: "plain", format: .plain),
            .init(id: "word-far", duration: 240),
            .init(id: "rank-two", format: .line, rank: 2),
            .init(id: "word-match", duration: 201),
            .init(id: "missing", format: nil, preview: ""),
            .init(id: "rank-one", format: .plain, rank: 1),
            .init(id: "line", format: .line),
        ]
        #expect(
            ordered(versions).map(\.id) == [
                "word-match", "word-far", "rank-two", "line", "rank-one", "plain", "missing",
            ])
    }

    @Test func absentServerRanksPreserveLoadedContentAndMetadataRanking() {
        let versions: [RankingVersion] = [
            .init(id: "plain", format: .plain),
            .init(id: "pending", duration: 200),
            .init(id: "late", duration: 200, hasText: true, actualTiming: .word, lastTimestamp: 240),
            .init(id: "fit", duration: 225, hasText: true, actualTiming: .word, lastTimestamp: 190),
            .init(id: "empty", hasText: false),
            .init(id: "chosen", format: nil, hasText: false),
        ]
        #expect(
            ordered(versions, chosenId: "chosen").map(\.id) == [
                "chosen", "fit", "late", "pending", "plain", "empty",
            ])
    }

    @Test func chosenVersionStaysFirstEvenWhenUnavailable() {
        let versions: [RankingVersion] = [
            .init(id: "line", format: .line, duration: 200),
            .init(id: "chosen", format: nil, preview: ""),
            .init(id: "word", format: .word, duration: 220),
        ]
        #expect(ordered(versions, chosenId: "chosen").map(\.id) == ["chosen", "word", "line"])
    }

    @Test func unavailableVersionsFollowLyricsAndNonemptyPreviews() {
        let versions: [RankingVersion] = [
            .init(id: "missing", format: nil, duration: 200),
            .init(id: "empty", format: nil, preview: ""),
            .init(id: "whitespace", format: nil, preview: " \n\t "),
            .init(id: "preview", format: nil, preview: "A line"),
            .init(id: "plain", format: .plain),
            .init(id: "word", format: .word, preview: ""),
        ]
        #expect(ordered(versions).map(\.id) == ["word", "preview", "plain", "missing", "empty", "whitespace"])
    }

    @Test func wordTimingPrecedesLineAndPlainBeforeLengthComparison() {
        let versions: [RankingVersion] = [
            .init(id: "plain", format: .plain, duration: 200),
            .init(id: "line", format: .line, duration: 220),
            .init(id: "word", format: .word),
        ]
        #expect(ordered(versions).map(\.id) == ["word", "line", "plain"])
    }

    @Test func closerLengthsPrecedeDistantAndUnknownLengths() {
        let versions: [RankingVersion] = [
            .init(id: "unknown"),
            .init(id: "long", duration: 220),
            .init(id: "short", duration: 195),
            .init(id: "match", duration: 201),
        ]
        #expect(ordered(versions).map(\.id) == ["match", "short", "long", "unknown"])
    }

    @Test func lengthsWithinTwoSecondsTieInServerOrder() {
        let versions: [RankingVersion] = [
            .init(id: "outside", duration: 202.01),
            .init(id: "upper-bound", duration: 202),
            .init(id: "exact", duration: 200),
            .init(id: "lower-bound", duration: 198),
        ]
        #expect(ordered(versions).map(\.id) == ["upper-bound", "exact", "lower-bound", "outside"])
    }

    @Test func equalDistancesAndUnknownLengthsKeepServerOrder() {
        let versions: [RankingVersion] = [
            .init(id: "unknown-first"),
            .init(id: "short", duration: 195),
            .init(id: "unknown-second"),
            .init(id: "long", duration: 205),
            .init(id: "short-again", duration: 195),
        ]
        #expect(ordered(versions).map(\.id) == ["short", "long", "short-again", "unknown-first", "unknown-second"])
    }

    @Test(arguments: [nil, .nan, .infinity, -1] as [TimeInterval?])
    func unknownSongLengthKeepsKnownLengthsInServerOrder(songDuration: TimeInterval?) {
        let versions: [RankingVersion] = [
            .init(id: "unknown"),
            .init(id: "long", duration: 220),
            .init(id: "infinite", duration: .infinity),
            .init(id: "short", duration: 100),
            .init(id: "negative", duration: -1),
            .init(id: "nan", duration: .nan),
        ]
        #expect(
            ordered(versions, songDuration: songDuration).map(\.id) == [
                "long", "short", "unknown", "infinite", "negative", "nan",
            ])
    }

    @Test func invalidVersionLengthsFollowKnownLengths() {
        let versions: [RankingVersion] = [
            .init(id: "nan", duration: .nan),
            .init(id: "infinite", duration: .infinity),
            .init(id: "negative", duration: -1),
            .init(id: "known", duration: 220),
        ]
        #expect(ordered(versions).map(\.id) == ["known", "nan", "infinite", "negative"])
    }

    @Test func missingChosenVersionDoesNotOverrideRanking() {
        let versions: [RankingVersion] = [.init(id: "plain", format: .plain), .init(id: "word")]
        #expect(ordered(versions, chosenId: "missing").map(\.id) == ["word", "plain"])
    }

    @Test func loadedTimingOverridesAdvertisedFormats() {
        let versions: [RankingVersion] = [
            .init(id: "actual-line", format: .word, hasText: true, actualTiming: .line),
            .init(id: "actual-word", format: .plain, hasText: true, actualTiming: .word),
        ]
        #expect(ordered(versions).map(\.id) == ["actual-word", "actual-line"])
    }

    @Test func emptyAndFailedLoadsFollowVersionsWithText() {
        let versions: [RankingVersion] = [
            .init(id: "empty", format: .word, preview: "Advertised lyrics", hasText: false),
            .init(id: "failed", format: .line, hasText: false),
            .init(id: "plain", format: .plain, hasText: true, actualTiming: .plain),
            .init(id: "pending", format: .word),
        ]
        #expect(ordered(versions).map(\.id) == ["plain", "pending", "empty", "failed"])
    }

    @Test func loadedTextAndTimingOverrideMissingMetadata() {
        let versions: [RankingVersion] = [
            .init(id: "line", format: .line, hasText: true, actualTiming: .line),
            .init(id: "unlabeled", format: nil, hasText: true, actualTiming: .word),
        ]
        #expect(ordered(versions).map(\.id) == ["unlabeled", "line"])
    }

    @Test func loadedContentTiesKeepServerOrderAndProviderNumbers() {
        let versions: [RankingVersion] = [
            .init(
                id: "first", format: .plain, hasText: true, actualTiming: .word,
                lastTimestamp: 180, providerVersion: 1, providerCount: 2),
            .init(
                id: "second", hasText: true, actualTiming: .word,
                lastTimestamp: 190, providerVersion: 2, providerCount: 2),
        ]
        let result = ordered(versions)
        #expect(result == versions)
        #expect(result.map(\.title) == ["LRCLIB · 1 of 2", "LRCLIB · 2 of 2"])
    }

    @Test(arguments: ["empty", "failed"])
    func chosenVersionStaysFirstAfterAnEmptyOrFailedLoad(chosenId: String) {
        let versions: [RankingVersion] = [
            .init(id: "word", hasText: true, actualTiming: .word),
            .init(id: "empty", format: .plain, hasText: false),
            .init(id: "failed", format: nil, hasText: false),
        ]
        let result = ordered(versions, chosenId: chosenId)
        #expect(result.first?.id == chosenId)
        #expect(result.dropFirst().first?.id == "word")
    }

    @Test func completedRequestPrecedesPendingWithinTheSameTextAndTimingTier() {
        let versions: [RankingVersion] = [
            .init(id: "pending", duration: 200),
            .init(id: "loaded", duration: 240, hasText: true, actualTiming: .word),
        ]
        #expect(ordered(versions).map(\.id) == ["loaded", "pending"])
    }

    @Test func contentFitPrecedesMetadataLengthProximity() {
        let versions: [RankingVersion] = [
            .init(id: "late", duration: 200, hasText: true, actualTiming: .word, lastTimestamp: 240),
            .init(id: "early", duration: 200, hasText: true, actualTiming: .word, lastTimestamp: 110),
            .init(id: "fit", duration: 225, hasText: true, actualTiming: .word, lastTimestamp: 190),
        ]
        #expect(ordered(versions).map(\.id) == ["fit", "late", "early"])
    }

    @Test func contentFitIncludesCoverageAndOverrunBoundaries() {
        let versions: [RankingVersion] = [
            .init(id: "early", duration: 200, hasText: true, actualTiming: .line, lastTimestamp: 119.99),
            .init(id: "late", duration: 200, hasText: true, actualTiming: .line, lastTimestamp: 205.01),
            .init(id: "minimum", duration: 225, hasText: true, actualTiming: .line, lastTimestamp: 120),
            .init(id: "maximum", duration: 225, hasText: true, actualTiming: .line, lastTimestamp: 205),
        ]
        #expect(ordered(versions).map(\.id) == ["minimum", "maximum", "early", "late"])
    }

    @Test(arguments: [nil, .nan, .infinity, -1] as [TimeInterval?])
    func unavailableContentCoverageUsesMetadataLengths(lastTimestamp: TimeInterval?) {
        let versions: [RankingVersion] = [
            .init(id: "long", duration: 225, hasText: true, actualTiming: .word, lastTimestamp: lastTimestamp),
            .init(id: "match", duration: 200, hasText: true, actualTiming: .word, lastTimestamp: lastTimestamp),
        ]
        #expect(ordered(versions).map(\.id) == ["match", "long"])
    }

    @Test func omittedLoadedFactsPreserveMetadataRanking() {
        let versions: [RankingVersion] = [
            .init(id: "plain", format: .plain, duration: 200),
            .init(id: "word-far", duration: 240),
            .init(id: "word-match", duration: 201),
            .init(id: "missing", format: nil, preview: ""),
        ]
        let metadataOnly = LyricsVersionRanking.ordered(versions, chosenId: nil, songDuration: 200) {
            .init(id: $0.id, format: $0.format, preview: $0.preview, duration: $0.duration)
        }
        #expect(ordered(versions) == metadataOnly)
        #expect(metadataOnly.map(\.id) == ["word-match", "word-far", "plain", "missing"])
    }

    @Test func providerLabelsStayWithTheirServerVersions() {
        let formats: [AllstarrLyricsFormat] = [.plain, .word, .line]
        let versions = formats.enumerated().map { index, format in
            RankingVersion(
                id: "lrclib:\(index)", format: format, providerVersion: index + 1, providerCount: formats.count)
        }
        let result = ordered(versions)
        #expect(result == [versions[1], versions[2], versions[0]])
        #expect(result.map(\.providerVersion) == [2, 3, 1])
        #expect(result.map(\.providerCount) == [3, 3, 3])
        #expect(result.map(\.title) == ["LRCLIB · 2 of 3", "LRCLIB · 3 of 3", "LRCLIB · 1 of 3"])
    }

    private func ordered(
        _ versions: [RankingVersion], chosenId: String? = nil, songDuration: TimeInterval? = 200
    ) -> [RankingVersion] {
        LyricsVersionRanking.ordered(versions, chosenId: chosenId, songDuration: songDuration) {
            .init(
                id: $0.id, format: $0.format, preview: $0.preview, duration: $0.duration,
                hasText: $0.hasText, actualTiming: $0.actualTiming, lastTimestamp: $0.lastTimestamp,
                rank: $0.rank, score: $0.score
            )
        }
    }
}

private struct RankingVersion: Equatable {
    let id: String
    var format: AllstarrLyricsFormat? = .word
    var preview: String?
    var duration: TimeInterval?
    var hasText: Bool?
    var actualTiming: AllstarrLyricsFormat?
    var lastTimestamp: TimeInterval?
    var rank: Int?
    var score: Double?
    var providerVersion = 1
    var providerCount = 1

    var title: String {
        AllstarrLyricsVersionLabels.title(providerName: "LRCLIB", version: providerVersion, count: providerCount)
    }
}
