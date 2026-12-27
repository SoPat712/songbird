import Foundation
import LyricsKit
import ServerKit
import SongbirdModels

struct LyricsVersion: Identifiable, Sendable {
    let id: String
    let sourceId: String
    let providerName: String
    let detail: String
    let format: AllstarrLyricsFormat?
    let preview: String?
    let duration: TimeInterval?
    let score: Double?
    let rank: Int?
    let reasons: [String]?
    /// The server found no lyrics for this source, so they aren't requested.
    let isUnavailable: Bool
    /// The server is still looking for this source's lyrics, so there's nothing to request yet.
    let isPending: Bool
    private(set) var lyrics: Lyrics?
    private(set) var timeline: LyricsVersionTimeline?
    let providerVersion: Int
    let providerCount: Int

    var title: String {
        AllstarrLyricsVersionLabels.title(providerName: providerName, version: providerVersion, count: providerCount)
    }

    init(
        id: String, sourceId: String, providerName: String, detail: String,
        format: AllstarrLyricsFormat?, preview: String?, lyrics: Lyrics?,
        duration: TimeInterval? = nil,
        score: Double? = nil, rank: Int? = nil, reasons: [String]? = nil, isUnavailable: Bool = false,
        isPending: Bool = false, providerVersion: Int = 1, providerCount: Int = 1
    ) {
        self.id = id
        self.sourceId = sourceId
        self.providerName = providerName
        self.detail = detail
        self.format = format
        self.preview = preview
        self.duration = duration
        self.score = score
        self.rank = rank
        self.reasons = reasons
        self.isUnavailable = isUnavailable
        self.isPending = isPending
        self.lyrics = lyrics
        self.providerVersion = providerVersion
        self.providerCount = providerCount
        timeline = lyrics.flatMap(LyricsVersionTimeline.init(lyrics:))
    }

    func withLyrics(_ content: LyricsVersionContent?) -> LyricsVersion {
        var version = self
        version.lyrics = content?.lyrics
        version.timeline = content?.timeline
        return version
    }
}

struct LyricsVersionContent: Sendable {
    let lyrics: Lyrics
    let timeline: LyricsVersionTimeline?

    /// Builds the preview's timing where the lyrics load, off the main actor.
    init(lyrics: Lyrics) {
        self.lyrics = lyrics
        timeline = LyricsVersionTimeline(lyrics: lyrics)
    }
}

/// What a version card's live preview needs from timed lyrics: the non-blank lines, their sung words,
/// and the full viewer's rules for which line is current, so both change lines together.
struct LyricsVersionTimeline: Sendable {
    struct Line: Identifiable, Equatable, Sendable {
        /// The line's index in the lyrics.
        let id: Int
        let text: String
        let isBackground: Bool
        let accessibilityLabel: String
        /// The text in reading order, timed where a word is sung; empty unless the lyrics are word-timed.
        let segments: [Segment]
    }

    struct Segment: Equatable, Sendable {
        let text: String
        let word: Word?
    }

    struct Word: Equatable, Sendable {
        let start: TimeInterval
        let end: TimeInterval
    }

    struct Selection: Equatable, Sendable {
        /// The sung line, as in the full viewer.
        let current: Int?
        /// The line kept a third of the way down: the sung one, else the next one to sing.
        let focus: Int?
        /// The position emphasis is judged at, a little ahead of the song like the full viewer's.
        let position: TimeInterval
    }

    private struct Lead: Sendable {
        let index: Int
        let start: TimeInterval
    }

    let lines: [Line]
    let usesWordTiming: Bool
    private let timeline: LyricsTimeline
    private let transition: LyricsLineTransition
    private let interludes: [LyricInterlude]
    private let leads: [Lead]

    /// Nil for plain lyrics, which have no current line.
    init?(lyrics: Lyrics) {
        guard lyrics.timing != .plain else { return nil }
        let interludes = LyricInterlude.gaps(in: lyrics)
        var timed = lyrics
        for index in timed.lines.indices {
            guard let start = timed.lines[index].start,
                let gap = interludes.first(where: {
                    $0.start >= start && $0.start < (timed.lines[index].end ?? .infinity)
                })
            else { continue }
            // As in the full viewer: an inferred end never carries a line into an interlude.
            timed.lines[index].end = gap.start
        }
        self.interludes = interludes
        timeline = LyricsTimeline(lyrics: timed)
        transition = LyricsLineTransition(lyrics: timed)
        usesWordTiming = lyrics.timing == .word
        let lines = lyrics.lines.enumerated().compactMap { index, line -> Line? in
            guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Line(
                id: index, text: line.text, isBackground: line.part == .background,
                accessibilityLabel: LyricsRow.singerLabel(for: line.singer).map { "\($0), \(line.text)" } ?? line.text,
                segments: lyrics.timing == .word ? Self.segments(of: line) : []
            )
        }
        self.lines = lines
        let leadLines = lines.contains { !$0.isBackground } ? lines.filter { !$0.isBackground } : lines
        leads = leadLines.compactMap { line in
            lyrics.lines[line.id].start.flatMap { $0.isFinite ? Lead(index: line.id, start: $0) : nil }
        }
    }

    func selection(at position: TimeInterval) -> Selection {
        let position = transition.selectionPosition(at: position)
        if let interlude = interludes.first(where: { $0.contains(position) }) {
            return Selection(current: nil, focus: interlude.followingLineIndex, position: position)
        }
        if let current = timeline.currentLineIndex(at: position) {
            return Selection(current: current, focus: current, position: position)
        }
        let upcoming = leads.first { $0.start > position }?.index
        // A short silent gap keeps its outgoing line until the next one takes over.
        let outgoing = upcoming == nil ? nil : leads.last { $0.start <= position }?.index
        return Selection(current: outgoing, focus: outgoing ?? upcoming ?? leads.last?.index, position: position)
    }

    /// Background vocals light while they are sung, alongside their lead.
    func isActive(_ line: Line, in selection: Selection) -> Bool {
        line.id == selection.current
            || (line.isBackground && timeline.isLineActive(lineIndex: line.id, at: selection.position))
    }

    private static func segments(of line: LyricLine) -> [Segment] {
        var segments: [Segment] = []
        var cursor = line.text.startIndex
        for word in LyricsSoftMotion.presentationWords(in: line) where !word.text.isEmpty {
            guard let range = line.text.range(of: word.text, range: cursor..<line.text.endIndex) else { continue }
            if cursor < range.lowerBound {
                segments.append(Segment(text: String(line.text[cursor..<range.lowerBound]), word: nil))
            }
            segments.append(Segment(text: String(line.text[range]), word: Word(start: word.start, end: word.end)))
            cursor = range.upperBound
        }
        guard !segments.isEmpty else { return [] }
        if cursor < line.text.endIndex {
            segments.append(Segment(text: String(line.text[cursor...]), word: nil))
        }
        return segments
    }
}

struct LyricsVersionsSnapshot: Sendable {
    let versions: [LyricsVersion]
    /// Updated at once when the listener keeps a version, before allstarr confirms it.
    var chosenId: String?
    var revision: AllstarrLyricsRevision
    /// Lyrics that came with the list, by source; their cards fill in without a request each.
    var inlineLyrics: [String: LyricsVersionContent] = [:]
    /// Sources whose lyrics still need a request each, for servers that don't send them with the list.
    var idsNeedingLyrics: [String] = []

    func ranked(
        songDuration: TimeInterval?, cachedLyrics: [String: LyricsVersionContent] = [:],
        completedLyricsIDs: Set<String> = []
    ) -> LyricsVersionsSnapshot {
        LyricsVersionsSnapshot(
            versions: LyricsVersionRanking.ordered(versions, chosenId: chosenId, songDuration: songDuration) {
                version in
                let hasCompleted = completedLyricsIDs.contains(version.sourceId)
                let lyrics = hasCompleted ? cachedLyrics[version.sourceId]?.lyrics : version.lyrics
                let lastTimestamp = lyrics?.lines.flatMap { line in
                    [line.start, line.end].compactMap { $0 } + line.words.flatMap { [$0.start, $0.end] }
                }.filter { $0.isFinite && $0 >= 0 }.max()
                return .init(
                    id: version.id, format: version.format, preview: version.preview, duration: version.duration,
                    hasText: lyrics.map {
                        $0.lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    }
                        ?? (hasCompleted || version.isUnavailable ? false : nil),
                    actualTiming: lyrics.flatMap { AllstarrLyricsFormat(rawValue: $0.timing.rawValue) },
                    lastTimestamp: lastTimestamp, rank: version.rank, score: version.score
                )
            },
            chosenId: chosenId, revision: revision, inlineLyrics: inlineLyrics, idsNeedingLyrics: idsNeedingLyrics
        )
    }
}

protocol LyricsVersionsProvider: Sendable {
    func versions(for track: PlayableTrack) async throws -> LyricsVersionsSnapshot?
}

struct CurrentLyricsVersionsProvider: LyricsVersionsProvider {
    let service: AllstarrService

    func versions(for track: PlayableTrack) async throws -> LyricsVersionsSnapshot? {
        guard let sources = try await service.lyricsSources(itemId: track.id) else { return nil }
        try Task.checkCancellation()
        let chosenLyrics: Lyrics?
        if sources.chosen != nil {
            chosenLyrics = try? await service.connection.musicLibrary.lyrics(
                itemId: track.id,
                allstarrRich: service.capabilities?.supports(.lyricsRich) == true
            )
        } else {
            chosenLyrics = nil
        }
        try Task.checkCancellation()
        let versions = sources.sources.map { source in
            let isChosen = source.id == sources.chosen?.sourceId
            let lyrics = isChosen ? chosenLyrics : nil
            let detail: String
            if lyrics != nil {
                detail =
                    track.duration.map {
                        String(localized: "Same length as your song · \(AllstarrPresentation.duration($0))")
                    }
                    ?? String(localized: "Same length as your song")
            } else {
                detail = String(
                    localized: "Preview only", comment: "Only a preview of this lyrics version is available.")
            }
            return LyricsVersion(
                id: source.id, sourceId: source.id,
                providerName: AllstarrPresentation.lyricsProviderName(source.id),
                detail: detail, format: source.format, preview: source.preview, lyrics: lyrics,
                score: source.score, rank: source.rank, reasons: source.reasons
            )
        }
        return LyricsVersionsSnapshot(
            versions: versions,
            chosenId: sources.chosen?.sourceId, revision: sources.revision
        )
    }
}

struct LiveLyricsVersionsProvider: LyricsVersionsProvider {
    let service: AllstarrService

    func versions(for track: PlayableTrack) async throws -> LyricsVersionsSnapshot? {
        guard let sources = try await service.lyricsVersionSources(itemId: track.id) else { return nil }
        try Task.checkCancellation()
        let providerIDs = sources.sources.map { source in
            source.providerId ?? String(source.id.split(separator: ":", maxSplits: 1).first ?? Substring(source.id))
        }
        let versions = sources.sources.enumerated().map { index, source in
            let providerID = providerIDs[index]
            let count = providerIDs.filter { $0 == providerID }.count
            let ordinal = providerIDs.prefix(index + 1).filter { $0 == providerID }.count
            return LyricsVersion(
                id: source.id, sourceId: source.id,
                providerName: source.providerName ?? AllstarrPresentation.lyricsProviderName(providerID),
                detail: AllstarrLyricsVersionLabels.detail(
                    title: source.title.map { MediaTitleFormatting.song($0) },
                    album: source.album.map { MediaTitleFormatting.album($0) },
                    duration: source.duration, songDuration: track.duration
                ),
                format: source.format, preview: source.preview, lyrics: nil,
                duration: source.duration,
                score: source.score, rank: source.rank, reasons: source.reasons,
                isUnavailable: source.state == .unavailable, isPending: source.state == .pending,
                providerVersion: ordinal, providerCount: count
            )
        }
        return LyricsVersionsSnapshot(
            versions: versions,
            chosenId: sources.chosen?.sourceId, revision: sources.revision,
            // Built here, off the main actor, like lyrics that load one at a time.
            inlineLyrics: sources.lyrics.mapValues(LyricsVersionContent.init(lyrics:)),
            idsNeedingLyrics: sources.idsNeedingLyrics
        )
    }
}

enum LyricsVersionsProviders {
    static func make(service: AllstarrService) -> any LyricsVersionsProvider {
        let current = CurrentLyricsVersionsProvider(service: service)
        if AllstarrPresentation.supportsLyricsVersions(
            isAllstarr: service.connection.isAllstarr, capabilities: service.capabilities
        ) {
            return LiveLyricsVersionsProvider(service: service)
        }
        return current
    }
}
