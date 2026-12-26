#if DEBUG
import DesignSystem
import LyricsKit
import PlaybackEngine
import ServerKit
import SongbirdModels
import SwiftUI

/// The wide window's player bar at the widths it has on an iPad, over a busy light page and a dark one, without a
/// server or a playing song. Words after `fixture-player-bar:`, with commas between them, change what it shows: `long`,
/// `shuffle`, `repeat`, `one`, `paused`, `loading`, `lyrics`, `end` (nothing next), `pale`, `nocover` and `large`.
struct DebugPlayerBarScreen: View {
    private let states: Set<String>
    @State private var cover: URL?

    /// Beside the sidebar with the iPad sideways, two windows in between, upright beside it, and a small window.
    private static let widths: [CGFloat] = [760, 640, 540, 498, 440]

    init(query: String) {
        states = Set(query.split(separator: ",").map(String.init))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                bars.environment(\.colorScheme, .light)
                bars.environment(\.colorScheme, .dark)
            }
        }
        .ignoresSafeArea()
        .task {
            guard !states.contains("nocover") else { return }
            cover = DebugArtworkFile.landscape(pale: states.contains("pale"))
        }
    }

    private var bars: some View {
        VStack(spacing: 14) {
            ForEach(Self.widths, id: \.self) { width in
                bar.environment(\.playerBarPieces, pieces(width: width)).frame(width: width)
            }
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .background { DebugBusyPage() }
        .clipped()
        .dynamicTypeSize(states.contains("large") ? .xxxLarge : .large)
    }

    private func pieces(width: CGFloat) -> PlayerBarPieces {
        PlayerBarPieces(
            room: width + 2 * PlayerBarPieces.margin,
            narrowestTitle: PlayerBarPieces.narrowestTitle(textScale: states.contains("large") ? 1.4 : 1))
    }

    private var bar: some View {
        let isPlaying = !states.contains("paused")
        let isLong = states.contains("long")
        return PlayerBar(
            song: MiniPlayerSong(
                track: PlayableTrack(
                    id: "bar",
                    title: isLong
                        ? "What the Evening Said to the River Before the Lights Came On" : "Two Moons Over Ohio",
                    artist: isLong
                        ? "Juno Reyes, Ada Mirren, The Lantern Choir & The Tidelines" : "Juno Reyes & Ada Mirren",
                    album: "Lakeshore", duration: 252, artworkURL: cover),
                isPlaying: isPlaying, canGoNext: !states.contains("end"),
                rows: states.contains("lyrics") ? MiniPlayerRows(top: .title, bottom: .currentLyric) : .standard,
                lyricsTimeline: states.contains("lyrics") ? MiniPlayerLyricsTimeline(lyrics: Self.lyrics) : nil,
                lyricsClock: LyricsClock(anchor: PlaybackTimingAnchor(position: 2), perceptualLead: 0),
                measures: .bar),
            status: states.contains("loading") ? .loading : isPlaying ? .playing : .paused,
            isShuffled: states.contains("shuffle"),
            repeatMode: states.contains("one") ? .one : states.contains("repeat") ? .all : .off,
            fixedPosition: 0.4)
    }

    private static let lyrics = Lyrics(
        timing: .line,
        lines: [
            LyricLine(id: 1, start: 0, end: 5, text: "Meet me by the river"),
            LyricLine(id: 2, start: 5, end: 10, text: "Watch the evening turn to gold"),
        ])
}

/// Covers in many colors with words under them, as a page the bar has to stand out from.
private struct DebugBusyPage: View {
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 16)], spacing: 16) {
            ForEach(0..<32, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(
                            Color(
                                hue: (Double(index) * 0.37).truncatingRemainder(dividingBy: 1),
                                saturation: index % 5 == 0 ? 0 : 0.6, brightness: index % 3 == 0 ? 0.95 : 0.5)
                        )
                        .aspectRatio(1, contentMode: .fit)
                    Text("Paper Moons").font(.subheadline.weight(.semibold))
                    Text("Juno Reyes").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(.systemBackground))
    }
}

#Preview("Player bar") {
    DebugPlayerBarScreen(query: "shuffle")
}

#Preview("Player bar · Long, large text") {
    DebugPlayerBarScreen(query: "long,large,repeat")
}
#endif
