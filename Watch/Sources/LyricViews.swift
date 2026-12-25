import LyricsKit
import SwiftUI
import WatchLink

/// One lyric line. A word-timed line fills in word by word with a soft edge, as on the phone; the fill runs on
/// a frame timeline only while `animates` (screen awake, playing), and is drawn once otherwise.
struct SweepText: View {
    let line: WatchLyrics.Line
    let anchor: WatchPlaybackAnchor
    let animates: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The line's type size, which sets the feather's width as on the phone.
    @ScaledMetric(relativeTo: .title3) private var fontSize: CGFloat = 19

    var body: some View {
        if line.isWordTimed {
            // Built once per line; each frame only redraws the fill.
            let text = sweepText
            if animates {
                TimelineView(.animation) { context in
                    text.textRenderer(renderer(at: anchor.position(at: context.date)))
                }
            } else {
                text.textRenderer(renderer(at: anchor.position(at: .now)))
            }
        } else {
            Text(line.text)
        }
    }

    private func renderer(at position: TimeInterval) -> SweepRenderer {
        SweepRenderer(position: position, edge: fontSize * LyricsStyle.softSweepEdge, reduceMotion: reduceMotion)
    }

    private var sweepText: Text {
        line.pieces.reduce(Text(verbatim: "")) { text, piece in
            var word = Text(verbatim: piece.text)
            if let start = piece.start, let end = piece.end {
                word = word.customAttribute(WordSweep(start: start, end: end))
            }
            // Interpolated text keeps each piece's attribute for the renderer.
            return Text("\(text)\(word)")
        }
    }
}

/// When one word's sweep runs.
private struct WordSweep: TextAttribute, Equatable {
    let start: TimeInterval
    let end: TimeInterval
}

/// Lights the sung part of the line with the phone's soft sweep: one continuous edge through the words and the
/// gaps between them, averaged over a short window so it eases between words' speeds, with a feather ahead.
private struct SweepRenderer: TextRenderer {
    let position: TimeInterval
    let edge: CGFloat
    let reduceMotion: Bool

    /// White to clear along a smoothstep, so the feather has no visible start or end.
    private static let feather = Gradient(
        stops: (0...6).map { step in
            let x = Double(step) / 6
            return Gradient.Stop(color: .white.opacity(1 - x * x * (3 - 2 * x)), location: x)
        })

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var segments: [LyricsSweepSegment] = []
        var width = 0.0
        for line in layout {
            for run in line {
                let runWidth = Double(run.typographicBounds.rect.width)
                if let sweep = run[WordSweep.self], sweep.end >= sweep.start {
                    segments.append(
                        LyricsSweepSegment(
                            start: sweep.start, end: sweep.end, lowerBound: width, upperBound: width + runWidth
                        ))
                }
                width += runWidth
            }
        }
        let brightEdge = CGFloat(
            LyricsSoftMotion.smoothedBrightEdge(
                at: position, segments: segments, lineWidth: width, edgeWidth: Double(edge),
                window: LyricsStyle.softSweepSmoothing
            ))
        var advance: CGFloat = 0
        for line in layout {
            for run in line {
                let rect = run.typographicBounds.rect
                let runAdvance = advance
                advance += rect.width
                context.drawLayer { layer in
                    var dimmed = layer
                    dimmed.opacity *= LyricsStyle.softUnsungOpacity
                    dimmed.draw(run, options: .disablesSubpixelQuantization)
                    var filled = layer
                    if reduceMotion {
                        // Whole words light as the edge reaches them, without a moving feather.
                        guard brightEdge > runAdvance else { return }
                    } else {
                        let lit = rect.minX + brightEdge - runAdvance
                        guard lit > rect.minX - edge else { return }
                        filled.clipToLayer { mask in
                            mask.fill(
                                Path(rect.insetBy(dx: -edge, dy: -rect.height)),
                                with: .linearGradient(
                                    Self.feather,
                                    startPoint: CGPoint(x: lit, y: rect.midY),
                                    endPoint: CGPoint(x: lit + edge, y: rect.midY)
                                ))
                        }
                    }
                    filled.draw(run, options: .disablesSubpixelQuantization)
                }
            }
        }
    }
}

/// The phone's interlude dots: they light one by one across the gap and breathe while it lasts.
struct InterludeDots: View {
    let gap: WatchLyrics.Gap
    let anchor: WatchPlaybackAnchor
    let animates: Bool
    var size: CGFloat = 7
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if animates {
            TimelineView(.animation) { context in dots(at: anchor.position(at: context.date)) }
        } else {
            dots(at: anchor.position(at: .now))
        }
    }

    private func dots(at position: TimeInterval) -> some View {
        let progress = gap.progress(at: position)
        return HStack(spacing: size) {
            ForEach(0..<3, id: \.self) { index in
                let lit = min(1, max(0, progress * 3 - Double(index)))
                Circle()
                    .fill(.primary.opacity(0.32 + 0.68 * lit))
                    .frame(width: size, height: size)
            }
        }
        .scaleEffect(reduceMotion || !animates ? 1 : 1 + 0.08 * sin(position * .pi * 2 / 2.4), anchor: .leading)
        .frame(height: size * 3, alignment: .leading)
        .accessibilityHidden(true)
    }
}

/// The sung line as tall as it needs, and the next one under it only where a row of it fits. Sharing the room between
/// them cut a sung line of two rows off after its first.
private struct SungLineOverNext: Layout {
    private static let spacing: CGFloat = 4

    private func heights(_ width: CGFloat?, _ height: CGFloat?, _ subviews: Subviews) -> (sung: CGFloat, next: CGFloat?)
    {
        guard let sungLine = subviews.first else { return (0, nil) }
        let sung = sungLine.sizeThatFits(ProposedViewSize(width: width, height: height)).height
        guard subviews.count > 1 else { return (sung, nil) }
        guard let height else {
            return (sung, subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        }
        let room = height - sung - Self.spacing
        let next = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: max(0, room))).height
        return (sung, next <= room ? next : nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (sung, next) = heights(proposal.width, proposal.height, subviews)
        let widest = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).width }.max()
        return CGSize(width: proposal.width ?? widest ?? 0, height: sung + (next.map { $0 + Self.spacing } ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let sungLine = subviews.first else { return }
        let (sung, next) = heights(bounds.width, proposal.height, subviews)
        sungLine.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: sung))
        guard subviews.count > 1 else { return }
        // A layout can't leave a view out, so without room it waits far below the screen.
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: next == nil ? bounds.minY + 10_000 : bounds.minY + sung + Self.spacing),
            proposal: ProposedViewSize(width: bounds.width, height: next ?? 0))
    }
}

/// Now Playing's lyric rows: the sung line, large and filling in, over the next line, dim; the interlude dots
/// over the line to come; or, with nothing being sung, `placeholder`. A timeline wakes the rows only when the
/// line changes, and with the wrist down (or paused) they're drawn once.
struct SungLines<Placeholder: View>: View {
    let lyrics: WatchLyrics?
    let now: WatchNowPlaying
    @ViewBuilder let placeholder: () -> Placeholder
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let lyrics, lyrics.timing != .plain, !lyrics.cues.isEmpty {
            let animates = !isLuminanceReduced && now.anchor.rate > 0
            if animates {
                TimelineView(.explicit(lyrics.changeDates(from: .now, anchor: now.anchor))) { context in
                    rows(lyrics, moment: lyrics.moment(at: now.anchor.position(at: context.date)), animates: true)
                }
            } else {
                rows(lyrics, moment: lyrics.moment(at: now.anchor.position(at: .now)), animates: false)
            }
        } else {
            placeholder()
        }
    }

    private func rows(_ lyrics: WatchLyrics, moment: WatchLyrics.Moment, animates: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            switch moment {
            case .line(let index):
                SungLineOverNext {
                    SweepText(line: lyrics.lines[index], anchor: now.anchor, animates: animates)
                        .font(.title3.weight(.bold))
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                    if let next = lyrics.line(after: index) {
                        Text(lyrics.lines[next].text)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(index)
                .transition(lineTransition)
            case .gap(let gap):
                VStack(alignment: .leading, spacing: 4) {
                    InterludeDots(gap: gap, anchor: now.anchor, animates: animates)
                    Text(lyrics.lines[gap.next].text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("gap-\(gap.next)")
                .transition(.opacity)
            case .silent:
                placeholder()
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeInOut(duration: reduceMotion ? 0.25 : 0.35), value: moment)
        .accessibilityElement(children: .combine)
    }

    private var lineTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .offset(y: 14).combined(with: .opacity),
            removal: .offset(y: -14).combined(with: .opacity)
        )
    }
}
