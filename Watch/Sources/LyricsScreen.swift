import SwiftUI
import WatchLink

/// Every line of the playing song. The Digital Crown scrolls; the sung line is bright and past lines dimmer;
/// tapping a line plays from it. VoiceOver browsing pauses following until the listener resumes it.
struct LyricsScreen: View {
    @Environment(WatchModel.self) private var model
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        if let now = model.nowPlaying, let lyrics = model.currentLyrics, !lyrics.lines.isEmpty {
            let animates = !isLuminanceReduced && now.anchor.rate > 0 && lyrics.timing != .plain
            // One list for playing, paused and dimmed: a second one started at the first line again on every pause,
            // tap and turn of the wrist.
            TimelineView(.explicit(animates ? lyrics.changeDates(from: .now, anchor: now.anchor) : [.now])) { context in
                LyricsList(
                    lyrics: lyrics, now: now, position: now.anchor.position(at: context.date), animates: animates)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "quote.bubble")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(model.isLoadingLyrics ? "Loading lyrics" : "No lyrics")
                    .font(.headline)
                if let song = model.nowPlaying?.song {
                    Text(song.title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .multilineTextAlignment(.center)
            .scenePadding(.horizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct LyricsList: View {
    let lyrics: WatchLyrics
    let now: WatchNowPlaying
    let position: TimeInterval
    let animates: Bool
    @Environment(WatchModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @AccessibilityFocusState(for: .voiceOver) private var focusedLine: Int?
    /// Set while the crown or a finger scrolls, and briefly after, so following doesn't fight the listener.
    @State private var isBrowsing = false
    @State private var browsingEnds: Task<Void, Never>?
    /// VoiceOver starts with following paused so the listener can explore without moving the lyrics.
    @State private var followsWithVoiceOver = false

    var body: some View {
        let moment = lyrics.moment(at: position)
        let finished = lyrics.finishedCount(at: position)
        let focus: Int? =
            switch moment {
            case .line(let index): index
            case .gap(let gap): gap.next
            case .silent: nil
            }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lyrics.lines.indices, id: \.self) { index in
                        if case .gap(let gap) = moment, gap.next == index {
                            InterludeDots(gap: gap, anchor: now.anchor, animates: animates, size: 6)
                                .padding(.vertical, 5)
                        }
                        row(index, isCurrent: moment == .line(index), isFinished: index < finished)
                            .accessibilityFocused($focusedLine, equals: index)
                            .id(index)
                    }
                }
                .padding(.vertical, 3)
                .scenePadding(.horizontal)
            }
            .onScrollPhaseChange { _, phase in
                // Following's own animation isn't the listener browsing: it held the next lines back for seconds.
                if phase == .animating { return }
                if phase.isScrolling {
                    browsingEnds?.cancel()
                    isBrowsing = true
                    followsWithVoiceOver = false
                } else {
                    browsingEnds?.cancel()
                    guard !voiceOverEnabled else { return }
                    browsingEnds = Task {
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        isBrowsing = false
                    }
                }
            }
            .onChange(of: focusedLine) { _, line in
                if line != nil { followsWithVoiceOver = false }
            }
            .onChange(of: voiceOverEnabled) { _, _ in
                browsingEnds?.cancel()
                followsWithVoiceOver = false
                isBrowsing = false
            }
            .onChange(of: focus, initial: true) { _, focus in
                guard let focus, !isBrowsing, !voiceOverEnabled || followsWithVoiceOver else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                    proxy.scrollTo(focus, anchor: UnitPoint(x: 0.5, y: 0.3))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if voiceOverEnabled, lyrics.timing != .plain {
                    let isFollowing = followsWithVoiceOver && !isBrowsing
                    Button {
                        browsingEnds?.cancel()
                        if isFollowing {
                            followsWithVoiceOver = false
                        } else {
                            isBrowsing = false
                            followsWithVoiceOver = true
                            if let focus {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                                    proxy.scrollTo(focus, anchor: UnitPoint(x: 0.5, y: 0.3))
                                }
                            }
                        }
                    } label: {
                        Text(isFollowing ? "Pause Following" : "Resume Following")
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .accessibilityHint(
                        isFollowing
                            ? Text("Keep the lyrics in place while you browse")
                            : Text("Follow the current lyric until you browse again"))
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ index: Int, isCurrent: Bool, isFinished: Bool) -> some View {
        let line = lyrics.lines[index]
        // Only the sung line runs the sweep; the rest are plain text.
        let text = Group {
            if isCurrent { SweepText(line: line, anchor: now.anchor, animates: animates) } else { Text(line.text) }
        }
        .font(.headline)
        .foregroundStyle(.primary.opacity(contrast == .increased || isCurrent ? 1 : isFinished ? 0.35 : 0.6))
        // The room between lines belongs to them: a short line alone is half as tall as a fingertip.
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        if let start = line.start {
            Button {
                if !voiceOverEnabled { isBrowsing = false }
                model.seek(to: start)
            } label: {
                text
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.text)
            .accessibilityHint("Play from here")
            .accessibilityValue(isCurrent ? Text("Current line") : Text(""))
        } else {
            text
        }
    }
}
