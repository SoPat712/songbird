import DesignSystem
import LyricsKit
import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI

struct LyricsVersionCard: View {
    /// How far a version's own lyrics request got.
    enum Load: Equatable {
        /// Not asked for: the server only offers previews, or it found nothing at this source.
        case notRequested
        case loading
        /// Answered, with or without lyrics.
        case loaded
        case failed
    }

    let version: LyricsVersion
    let title: String
    let isInUse: Bool
    /// Seconds into the song when it isn't the one playing, and in previews.
    let position: TimeInterval
    var load: Load = .notRequested
    /// Only the card in view follows the song frame by frame.
    var isSelected = true
    /// The shown song is the one playing, so the lyrics follow the player's clock.
    var isCurrentSong = false
    /// Which of the versions this is, spoken with its name.
    var pageLabel = ""
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isVisible = false
    @State private var fallbackTimelineID = UUID()
    @ScaledMetric(relativeTo: .body) private var plainSize: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            lyrics
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // A preview, not a viewer: touches go to the pager, so swiping between cards keeps working.
                .allowsHitTesting(false)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        // Flat, not glass: the cards sit over the song's moving colors and redraw while it plays.
        .allstarrGlassCard(cornerRadius: SongbirdRadius.cardLarge, usesGlass: false)
        // No name for the card as a whole: that hid its badges and its lyrics from VoiceOver.
        .accessibilityElement(children: .contain)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private var clock: LyricsClock {
        if isCurrentSong, let player {
            // A timing nudge belongs to the version in use; the others play as they are.
            var clock = player.lyricsClock
            if !isInUse { clock.offset = 0 }
            return clock
        }
        return LyricsClock(
            anchor: PlaybackTimingAnchor(position: position, timelineID: fallbackTimelineID), perceptualLead: 0
        )
    }

    @ViewBuilder
    private var lyrics: some View {
        if load == .loading {
            LyricsLinesPlaceholder()
        } else if let timeline = version.timeline {
            LyricsVersionLiveLines(
                timeline: timeline, clock: clock, ticks: isSelected && isVisible && scenePhase == .active
            )
        } else if let staticText {
            VStack(alignment: .leading, spacing: 12) {
                Color.clear
                    .overlay(alignment: .top) {
                        Text(staticText)
                            .font(.system(size: plainSize, weight: .heavy))
                            .tracking(-0.3)
                            .foregroundStyle(palette.primaryText.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 24)
                    }
                    .clipped()
                    .mask { LyricsVersionFade() }
                if let staticNote {
                    Text(staticNote)
                        .font(.caption)
                        .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text(missingMessage)
                .font(.subheadline)
                .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 24)
        }
    }

    /// The whole plain lyrics, else the server's short preview.
    private var staticText: String? {
        let text = version.lyrics?.lines.map(\.text).joined(separator: "\n") ?? version.preview
        return text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    private var staticNote: String? {
        if load == .failed { return Self.loadFailed }
        if load == .loaded, version.lyrics == nil {
            return String(
                localized: "Only a preview is available",
                comment: "Under a lyrics version whose full lyrics the server didn't return.")
        }
        if version.format == .plain || version.lyrics?.timing == .plain {
            return String(localized: "Plain lyrics don't follow along")
        }
        return nil
    }

    private var missingMessage: String {
        switch load {
        case .failed: Self.loadFailed
        case .loaded: Self.noLyrics
        case .notRequested where version.isUnavailable: Self.noLyrics
        case .notRequested, .loading: String(localized: "No text preview available")
        }
    }

    private static var loadFailed: String {
        String(localized: "Couldn't load this version", comment: "A lyrics version whose lyrics failed to load.")
    }

    private static var noLyrics: String {
        String(
            localized: "No lyrics from this source",
            comment: "A lyrics version whose provider found no lyrics for the song.")
    }

    private var format: AllstarrLyricsFormat? {
        version.lyrics.flatMap { AllstarrLyricsFormat(rawValue: $0.timing.rawValue) } ?? version.format
    }

    @ViewBuilder
    private var header: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                headerSource
                formatBadge
                inUseBadge
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    headerSource
                        .fixedSize(horizontal: true, vertical: true)
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        formatBadge
                        inUseBadge
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        headerSource
                        formatBadge
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    inUseBadge
                }
            }
        }
    }

    private var headerSource: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.caption2.bold())
                .textCase(.uppercase)
                .tracking(1.2)
                .lineLimit(1)
                .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                .accessibilityLabel(title)
                .accessibilityValue(pageLabel)
                .accessibilityAddTraits(.isHeader)
            if !version.detail.isEmpty {
                Text(version.detail)
                    .font(.caption)
                    .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var formatBadge: some View {
        if let format {
            Text(formatTitle(format))
                .font(.caption2.bold())
                .textCase(.uppercase)
                .tracking(1.2)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(palette.primaryText.opacity(0.1), in: .rect(cornerRadius: SongbirdRadius.chip))
                .accessibilityLabel(formatTitle(format))
        }
    }

    @ViewBuilder
    private var inUseBadge: some View {
        if isInUse {
            Label("In use", systemImage: "checkmark")
                .font(.caption.bold())
                .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                .fixedSize()
                .accessibilityLabel("In use")
        }
    }

    private func formatTitle(_ format: AllstarrLyricsFormat) -> String {
        switch format {
        case .word: String(localized: "Word-timed")
        case .line: String(localized: "Line-timed")
        case .plain: String(localized: "Plain")
        }
    }
}

/// The full viewer's soft look, quicker: a preview only has to show which line is sung.
private enum LyricsVersionLook {
    static let inactiveOpacity = 0.3
    static let fadeIn: TimeInterval = 0.2
    static let fadeOut: TimeInterval = 0.3
    static let resize: TimeInterval = 0.25
    static let follow: TimeInterval = 0.3
}

/// A small copy of the soft lyrics viewer that can't be touched: the current line rides a third of the way
/// down, bright and full size, the others dim and a little smaller, and sung words sweep in.
private struct LyricsVersionLiveLines: View {
    let timeline: LyricsVersionTimeline
    let clock: LyricsClock
    /// Follows every display frame; otherwise the lines move only when the clock changes.
    let ticks: Bool
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var lineSize: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var backgroundSize: CGFloat = 15

    private var readingAnchor: UnitPoint { UnitPoint(x: 0, y: dynamicTypeSize.isAccessibilitySize ? 0.1 : 0.33) }

    var body: some View {
        let increasedContrast = colorSchemeContrast == .increased
        let color = palette.primaryText
        let sweepEdge = LyricsSweepTuning.edge
        let sweepSmoothing = LyricsSweepTuning.smoothing
        // Line-timed lyrics only need to notice line changes; 30 times a second is plenty.
        let frameInterval: Double? = timeline.usesWordTiming ? nil : 1.0 / 30
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: frameInterval, paused: !ticks || clock.anchor.rate == 0)) { _ in
                let position = clock.position(at: LyricsFrameTime.hostTime)
                let selection = timeline.selection(at: position)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(timeline.lines) { line in
                                let isActive = timeline.isActive(line, in: selection)
                                // Only lines with sung words take the frame's position, so the rest don't redraw.
                                let sweeps = !line.segments.isEmpty && (isActive || line.isSung(at: position))
                                LyricsVersionLiveLine(
                                    line: line, isActive: isActive,
                                    sweepPosition: sweeps ? position : nil,
                                    fontSize: line.isBackground ? backgroundSize : lineSize, color: color,
                                    increasedContrast: increasedContrast, reduceMotion: reduceMotion,
                                    sweepEdge: sweepEdge, sweepSmoothing: sweepSmoothing
                                )
                                .equatable()
                                .id(line.id)
                            }
                        }
                        .padding(.top, 24)
                        // Room for the last lines to reach the reading position.
                        .padding(.bottom, geometry.size.height * 0.67)
                    }
                    .scrollDisabled(true)
                    .scrollIndicators(.hidden)
                    .onChange(of: selection.focus) { _, focus in
                        guard let focus else { return }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: LyricsVersionLook.follow)) {
                            proxy.scrollTo(focus, anchor: readingAnchor)
                        }
                    }
                    .task {
                        // Wait for the rows to enter the scroll view, then start on the current line.
                        await Task.yield()
                        guard !Task.isCancelled, let focus = selection.focus else { return }
                        proxy.scrollTo(focus, anchor: readingAnchor)
                    }
                }
            }
        }
        .mask { LyricsVersionFade() }
    }
}

extension LyricsVersionTimeline.Line {
    /// Whether a word of this line is being sung, so an outgoing line keeps sweeping while it fades.
    fileprivate func isSung(at position: TimeInterval) -> Bool {
        guard let first = segments.lazy.compactMap(\.word).first,
            let last = segments.last(where: { $0.word != nil })?.word
        else { return false }
        return position >= first.start && position < max(first.end, last.end)
    }
}

private struct LyricsVersionLiveLine: View, Equatable {
    let line: LyricsVersionTimeline.Line
    let isActive: Bool
    /// The song position for the word sweep; nil unless a word of this line is being sung.
    let sweepPosition: TimeInterval?
    let fontSize: CGFloat
    let color: Color
    let increasedContrast: Bool
    let reduceMotion: Bool
    let sweepEdge: Double
    let sweepSmoothing: TimeInterval

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.isActive == rhs.isActive && lhs.sweepPosition == rhs.sweepPosition
            && lhs.fontSize == rhs.fontSize && lhs.color == rhs.color && lhs.increasedContrast == rhs.increasedContrast
            && lhs.reduceMotion == rhs.reduceMotion && lhs.sweepEdge == rhs.sweepEdge
            && lhs.sweepSmoothing == rhs.sweepSmoothing
    }

    private var contrast: LyricsContrastStyle { LyricsContrastStyle(isIncreased: increasedContrast) }

    var body: some View {
        styledText
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            // Reduce Motion keeps every line one size; only the brightness changes.
            .scaleEffect(isActive || reduceMotion ? 1 : LyricsStyle.softInactiveScale, anchor: .leading)
            .animation(reduceMotion ? nil : .easeInOut(duration: LyricsVersionLook.resize), value: isActive)
            .opacity(isActive ? 1 : contrast.lineOpacity(LyricsVersionLook.inactiveOpacity))
            .animation(
                .easeInOut(duration: isActive ? LyricsVersionLook.fadeIn : LyricsVersionLook.fadeOut), value: isActive
            )
            .accessibilityLabel(line.accessibilityLabel)
            .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    @ViewBuilder
    private var styledText: some View {
        let text =
            lineText
            .font(.system(size: fontSize, weight: line.isBackground ? .bold : .heavy))
            .kerning(line.isBackground ? 0 : -0.3)
            .foregroundStyle(color)
        if line.segments.isEmpty {
            text.underline(increasedContrast && isActive)
        } else {
            text
                .textRenderer(
                    LyricsVersionSweep(
                        position: sweepPosition, activation: isActive ? 1 : 0, fontSize: fontSize, color: color,
                        unsungOpacity: increasedContrast
                            ? contrast.unsungWordOpacity(fullOpacity: 1) : LyricsStyle.softUnsungOpacity,
                        underlinesSungText: increasedContrast, reduceMotion: reduceMotion,
                        edge: sweepEdge, smoothing: sweepSmoothing
                    )
                )
                // Unsung words dim with the line's own fade, even under Reduce Motion.
                .animation(
                    .easeInOut(duration: isActive ? LyricsVersionLook.fadeIn : LyricsVersionLook.fadeOut),
                    value: isActive)
        }
    }

    private var lineText: Text {
        guard !line.segments.isEmpty else { return Text(line.text) }
        return line.segments.reduce(Text(verbatim: "")) { text, segment in
            let piece = Text(segment.text)
            guard let word = segment.word else { return text + piece }
            return text + piece.customAttribute(LyricsVersionWordTiming(start: word.start, end: word.end))
        }
    }
}

private struct LyricsVersionWordTiming: TextAttribute {
    let start: TimeInterval
    let end: TimeInterval
}

/// The soft viewer's word sweep, simplified: sung text full, unsung text dim, one feather between them.
private struct LyricsVersionSweep: TextRenderer {
    /// Nil draws the text plainly.
    let position: TimeInterval?
    var activation: Double
    let fontSize: CGFloat
    let color: Color
    let unsungOpacity: Double
    let underlinesSungText: Bool
    let reduceMotion: Bool
    /// The feather's width, relative to the font size.
    let edge: Double
    let smoothing: TimeInterval

    /// White to clear along a smoothstep, so the feather has no visible start or end.
    private static let feather = Gradient(
        stops: (0...6).map { step in
            let x = Double(step) / 6
            return Gradient.Stop(color: .white.opacity(1 - x * x * (3 - 2 * x)), location: x)
        })

    var animatableData: Double {
        get { activation }
        set { activation = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // Words advance along the unwrapped line, so the sweep carries across wraps.
        var segments: [LyricsSweepSegment] = []
        var lineWidth = 0.0
        if position != nil, activation > 0 {
            for line in layout {
                for run in line {
                    let width = Double(run.typographicBounds.rect.width)
                    defer { lineWidth += width }
                    guard let word = run[LyricsVersionWordTiming.self], word.start.isFinite, word.end.isFinite,
                        word.end >= word.start
                    else { continue }
                    if let last = segments.last, last.start == word.start, last.end == word.end {
                        segments[segments.count - 1] = LyricsSweepSegment(
                            start: last.start, end: last.end, lowerBound: last.lowerBound, upperBound: lineWidth + width
                        )
                    } else {
                        segments.append(
                            LyricsSweepSegment(
                                start: word.start, end: word.end, lowerBound: lineWidth, upperBound: lineWidth + width
                            ))
                    }
                }
            }
        }
        guard let position, !segments.isEmpty else {
            for line in layout {
                for run in line { context.draw(run, options: .disablesSubpixelQuantization) }
            }
            return
        }
        let featherWidth = fontSize * CGFloat(edge)
        let dimOpacity = 1 + (unsungOpacity - 1) * activation
        // One edge for the whole line, as the lyrics view moves it.
        let mask = LyricsSoftMotion.lineMask(
            at: position, segments: segments, lineWidth: lineWidth, edgeWidth: Double(featherWidth),
            smoothing: smoothing
        )
        var advance: CGFloat = 0
        for line in layout {
            for run in line {
                let rect = run.typographicBounds.rect
                // Where the sweep's fully lit side crosses this run, in the run's coordinates.
                let lit = rect.minX + CGFloat(mask.lowerBound) - advance
                let sourceFeather = CGFloat(mask.upperBound - mask.lowerBound)
                advance += rect.width
                if reduceMotion {
                    // Words light whole as they start instead of sweeping.
                    let hasStarted = run[LyricsVersionWordTiming.self].map { position >= $0.start } ?? false
                    if hasStarted {
                        drawSung(run, clippedAt: nil, featherWidth: sourceFeather, in: context)
                    } else {
                        drawUnsung(run, opacity: dimOpacity, in: context)
                    }
                } else if rect.maxX <= lit {
                    drawSung(run, clippedAt: nil, featherWidth: sourceFeather, in: context)
                } else if rect.minX >= lit + sourceFeather {
                    drawUnsung(run, opacity: dimOpacity, in: context)
                } else {
                    drawUnsung(run, opacity: dimOpacity, in: context)
                    drawSung(run, clippedAt: lit, featherWidth: sourceFeather, in: context)
                }
            }
        }
    }

    private func drawUnsung(_ run: Text.Layout.Run, opacity: Double, in context: GraphicsContext) {
        var dimmed = context
        dimmed.opacity *= opacity
        dimmed.draw(run, options: .disablesSubpixelQuantization)
    }

    private func drawSung(
        _ run: Text.Layout.Run, clippedAt lit: CGFloat?, featherWidth: CGFloat, in context: GraphicsContext
    ) {
        let rect = run.typographicBounds.rect
        var filled = context
        if let lit {
            filled.clipToLayer { mask in
                mask.fill(
                    Path(rect.insetBy(dx: -featherWidth, dy: -fontSize)),
                    with: .linearGradient(
                        Self.feather,
                        startPoint: CGPoint(x: lit, y: rect.midY),
                        endPoint: CGPoint(x: lit + featherWidth, y: rect.midY)
                    ))
            }
        }
        filled.draw(run, options: .disablesSubpixelQuantization)
        if underlinesSungText {
            filled.opacity *= activation
            filled.fill(Path(CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 1.5)), with: .color(color))
        }
    }
}

/// Softens the top and bottom edges of the lyrics.
private struct LyricsVersionFade: View {
    var body: some View {
        GeometryReader { geometry in
            let edge = min(0.5, 24 / max(1, geometry.size.height))
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: edge),
                    .init(color: .black, location: 1 - edge),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
        }
    }
}

struct LyricsVersionPlaceholder: View {
    @Environment(\.allstarrSheetPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    RoundedRectangle(cornerRadius: SongbirdRadius.mark).frame(width: 110, height: 16)
                    RoundedRectangle(cornerRadius: SongbirdRadius.mark).frame(maxWidth: 190).frame(height: 12)
                }
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: SongbirdRadius.chip).frame(width: 64, height: 20)
            }
            .foregroundStyle(palette.primaryText.opacity(0.15))
            LyricsLinesPlaceholder()
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .allstarrGlassCard(cornerRadius: SongbirdRadius.cardLarge, usesGlass: false)
        .accessibilityHidden(true)
    }
}

/// Still and flat: placeholders draw while the sheet slides up, so they mustn't animate.
private struct LyricsLinesPlaceholder: View {
    @Environment(\.allstarrSheetPalette) private var palette
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<5) { index in
                RoundedRectangle(cornerRadius: SongbirdRadius.mark)
                    .fill(palette.primaryText.opacity(0.15))
                    .frame(maxWidth: index.isMultiple(of: 2) ? .infinity : 210)
                    .frame(height: lineHeight)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading lyrics")
    }
}

private struct LyricsComparisonPreview: View {
    let trackTitle: String
    @State private var selectedID: String?

    init(selectedID: String? = "lrcred", trackTitle: String = "Two Moons Over Ohio") {
        self.trackTitle = trackTitle
        _selectedID = State(initialValue: selectedID)
    }

    var body: some View {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(id: 0, start: 88, end: 94, text: "Drove all night with the windows down"),
                LyricLine(
                    id: 1, start: 94, end: 101, text: "Two moons over Ohio",
                    words: [
                        LyricWord(start: 94, end: 95, text: "Two"), LyricWord(start: 95, end: 96, text: "moons"),
                        LyricWord(start: 96, end: 97.2, text: "over"), LyricWord(start: 97.2, end: 101, text: "Ohio"),
                    ]),
                LyricLine(id: 2, start: 94, end: 101, text: "(one for you, one for me)", part: .background),
                LyricLine(id: 3, start: 101, end: 106, text: "I never learned the names of stars"),
                LyricLine(id: 4, start: 106, end: 111, text: "but I learned yours"),
            ])
        let versions = [
            LyricsVersion(
                id: "lrcred", sourceId: "lrcred", providerName: "lrc.red", detail: "Same length as your song · 4:12",
                format: .word, preview: nil, lyrics: lyrics),
            LyricsVersion(
                id: "lrclib:23076259", sourceId: "lrclib:23076259", providerName: "LRCLIB",
                detail: "Same length as your song · 4:12", format: .line, preview: nil,
                lyrics: Lyrics(timing: .line, lines: lyrics.lines), providerVersion: 1, providerCount: 3
            ),
            LyricsVersion(
                id: "lrclib:23076260", sourceId: "lrclib:23076260", providerName: "LRCLIB",
                detail: "Two Moons Over Ohio (Live) · 4:31", format: .line, preview: nil,
                lyrics: Lyrics(
                    timing: .line,
                    lines: [
                        LyricLine(id: 0, start: 88, end: 94, text: "Two moons over Ohio"),
                        LyricLine(id: 1, start: 94, end: 101, text: "(one for you, one for me)"),
                        LyricLine(id: 2, start: 101, end: 106, text: "I never learned the names of stars"),
                        LyricLine(id: 3, start: 106, end: 111, text: "but I learned yours"),
                    ]), providerVersion: 2, providerCount: 3
            ),
            LyricsVersion(
                id: "lrclib:23076261", sourceId: "lrclib:23076261", providerName: "LRCLIB",
                detail: "Two Moons Over Ohio", format: .plain, preview: nil,
                lyrics: Lyrics(timing: .plain, lines: lyrics.lines), providerVersion: 3, providerCount: 3
            ),
            LyricsVersion(
                id: "backend", sourceId: "backend", providerName: "Your server", detail: "", format: .plain,
                preview: "Two moons over Ohio", lyrics: nil),
        ]
        WrongLyricsContent(
            track: PlayableTrack(id: "song", title: trackTitle, artist: "Juno Reyes", duration: 252),
            snapshot: LyricsVersionsSnapshot(
                versions: versions, chosenId: "lrcred", revision: .init(personal: nil, household: nil)),
            selectedID: $selectedID, position: 96.7, duration: 252, isPlaying: true, canSeek: true,
            isLoading: false, isSaving: false, hasLoadError: false, canReport: true,
            cancel: {}, back: {}, togglePlayback: {}, use: {}, clear: {}, report: {}, retry: {}
        )
    }
}

#Preview("Wrong lyrics · Compare live") { LyricsComparisonPreview().allstarrSheetPreview() }

#Preview("Wrong lyrics · Another version") {
    LyricsComparisonPreview(selectedID: "lrclib:23076260").allstarrSheetPreview()
}

#Preview("Wrong lyrics · Plain version") {
    LyricsComparisonPreview(selectedID: "lrclib:23076261").allstarrSheetPreview()
}

#Preview("Wrong lyrics · Long song title") {
    LyricsComparisonPreview(trackTitle: "Two Moons Over Ohio (Live at the Riverside Theater, Extended Version)")
        .allstarrSheetPreview()
}

#Preview("Wrong lyrics · Narrow in-use header") {
    LyricsVersionCard(
        version: LyricsVersion(
            id: "lrclib:23076259", sourceId: "lrclib:23076259", providerName: "LRCLIB",
            detail: "Same length as your song · 4:12", format: .word,
            preview: "Two moons over Ohio", lyrics: nil, providerVersion: 3, providerCount: 12
        ),
        title: "LRCLIB · 3 of 12", isInUse: true, position: 0
    )
    .frame(width: 328, height: 286)
    .padding(16)
    .allstarrSheetPreview()
}

#Preview("Wrong lyrics · Loading") {
    WrongLyricsContent(
        track: PlayableTrack(id: "song", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 252),
        snapshot: nil, selectedID: .constant(nil), position: 96.7, duration: 252, isPlaying: true, canSeek: true,
        isLoading: true, isSaving: false, hasLoadError: false, canReport: true,
        cancel: {}, back: {}, togglePlayback: {}, use: {}, clear: {}, report: {}, retry: {}
    )
    .allstarrSheetPreview()
}

#Preview("Wrong lyrics · Accessibility") {
    LyricsComparisonPreview().allstarrSheetPreview().dynamicTypeSize(.accessibility5)
}
