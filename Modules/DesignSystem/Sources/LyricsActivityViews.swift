import CoreGraphics
import SongbirdModels
import SwiftUI

/// What the lyric on the Lock Screen and in the Dynamic Island draws. Plain values, so the widget
/// draws it from its Live Activity and the app's test screen from made-up cases, with the same views.
public struct LyricsActivityDisplay: Equatable, Sendable {
    public var title: String
    public var artist: String
    /// The line being sung; nil in a break (`isBreak`) and without timed lyrics.
    public var line: String?
    public var next: String?
    /// The line in the listener's language, while lyrics are translated.
    public var translation: String?
    public var isBreak: Bool
    public var isPlaying: Bool
    /// The app was ended and the line may no longer be the one playing: the song itself shows.
    public var isStale: Bool

    public init(
        title: String, artist: String, line: String? = nil, next: String? = nil, translation: String? = nil,
        isBreak: Bool = false, isPlaying: Bool = true, isStale: Bool = false
    ) {
        self.title = title
        self.artist = artist
        self.line = line
        self.next = next
        self.translation = translation
        self.isBreak = isBreak
        self.isPlaying = isPlaying
        self.isStale = isStale
    }

    /// A line, or a break before one, shows; otherwise the song itself.
    public var showsLyrics: Bool { !isStale && (line != nil || isBreak) }

    /// What stands beneath the line: its translation, and without one the line to come.
    public var secondLine: String? { isBreak ? next : translation ?? next }

    /// "Title · Artist".
    public var songLine: String {
        let title = MediaTitleFormatting.song(self.title)
        let artist = MediaTitleFormatting.artist(self.artist)
        return artist.isEmpty ? title : "\(title) · \(artist)"
    }
}

/// The Lock Screen's banner: the cover, the line being sung large with the next beneath, and the song small.
public struct LyricsActivityLockScreenView: View {
    let display: LyricsActivityDisplay
    let cover: CGImage?

    public init(display: LyricsActivityDisplay, cover: CGImage?) {
        self.display = display
        self.cover = cover
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 14) {
            LyricsActivityCoverView(image: cover, side: 56)
            VStack(alignment: .leading, spacing: 4) {
                LyricsActivityLinesView(display: display, isLarge: false)
                if display.showsLyrics {
                    Text(verbatim: display.songLine)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .environment(\.colorScheme, .dark)
    }
}

/// The line being sung and the next; dots in a break; the song itself without a line or once stale. A new line
/// slides up into place and the old one out above it, not a shrink and
/// grow; each text has its own identity so iOS moves it instead of morphing one into the next.
public struct LyricsActivityLinesView: View {
    let display: LyricsActivityDisplay
    let isLarge: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(display: LyricsActivityDisplay, isLarge: Bool) {
        self.display = display
        self.isLarge = isLarge
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if display.showsLyrics {
                Group {
                    if display.isBreak {
                        Text(verbatim: LyricsActivityText.breakMark)
                            .accessibilityLabel(Text("Instrumental"))
                    } else {
                        Text(verbatim: display.line ?? "")
                    }
                }
                .font(isLarge ? .title3.weight(.semibold) : .headline)
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("line:" + (display.isBreak ? "•" : display.line ?? ""))
                .transition(reduceMotion ? .opacity : .push(from: .bottom))
                if let next = display.secondLine {
                    Text(verbatim: next)
                        .accessibilityLabel(
                            next == LyricsActivityText.breakMark ? Text("Instrumental next") : Text(verbatim: next)
                        )
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(display.translation == nil ? 0.5 : 0.75))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id("next:" + next)
                        .transition(reduceMotion ? .opacity : .push(from: .bottom))
                }
            } else {
                Text(verbatim: MediaTitleFormatting.song(display.title))
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(verbatim: MediaTitleFormatting.artist(display.artist))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(display.isPlaying || display.isStale ? 1 : 0.6)
        .accessibilityElement(children: .combine)
    }
}

/// The song's cover, rounded, or a note on a soft square without one.
public struct LyricsActivityCoverView: View {
    let image: CGImage?
    let side: CGFloat

    public init(image: CGImage?, side: CGFloat) {
        self.image = image
        self.side = side
    }

    public var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.14)
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.42, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The expanded Dynamic Island's parts, as the widget lays them out in its regions; the test screen stacks them.
public struct LyricsActivityIslandTop: View {
    let display: LyricsActivityDisplay

    public init(display: LyricsActivityDisplay) {
        self.display = display
    }

    public var body: some View {
        Text(verbatim: display.songLine)
            .font(.caption)
            .foregroundStyle(.white.opacity(0.65))
            .lineLimit(1)
    }
}

public struct LyricsActivityIslandMark: View {
    let display: LyricsActivityDisplay

    public init(display: LyricsActivityDisplay) {
        self.display = display
    }

    public var body: some View {
        Image(systemName: display.showsLyrics ? "quote.bubble.fill" : "music.note")
            .font(.caption)
            .foregroundStyle(.white.opacity(display.isPlaying ? 0.9 : 0.5))
            .accessibilityLabel(display.showsLyrics ? Text("Lyrics") : Text("Music"))
    }
}
