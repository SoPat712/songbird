import Ambience
import DesignSystem
import SwiftUI

/// The background of a card that stands for the next song: a window onto that song's own backdrop, the part of its
/// field that lies behind the card. Its color is the color the page will have there, and when the song starts, the
/// field grows out of the card. Up Next's card and the one over the lyrics share it. Clear without a cover and until
/// its colors are ready.
struct NextSongBackdrop: View {
    /// The song's place in the queue.
    let song: UUID
    /// The cover the player will show for the song.
    let cover: URL?
    let cornerRadius: CGFloat
    /// Where the card rests on screen, in global points, for one that slides in: it is a window onto the field there from
    /// the start. Without it, where the card is.
    var restingFrame: CGRect?
    /// The colors on the card, for its words: they change together with the window.
    @Binding var colors: ArtworkPalette?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The windows the card shows, the newest on top: a cover and its colors as the player's page will take them.
    /// There is more than one only while a new song's window fades in over the one before (`showWindow`).
    @State private var windows: [Window] = []

    private struct Window: Equatable {
        let cover: URL?
        let colors: ArtworkPalette
    }

    /// How long a new song's colors take to come in over the old: the time the page's field takes to turn.
    private static let turn: TimeInterval = 1.2

    var body: some View {
        ZStack {
            // Each keeps its own view while it is on the card: one made anew draws nothing for a frame.
            ForEach(windows, id: \.cover) { window in
                GeometryReader { proxy in
                    AmbientWindow(
                        artworkURL: window.cover, palette: window.colors,
                        frame: restingFrame ?? proxy.frame(in: .global))
                }
                .clipShape(.rect(cornerRadius: cornerRadius))
                .transition(.opacity)
            }
            // Before a song of the same album the card's field is the page's own, and nothing else would set the card
            // apart.
            RoundedRectangle(cornerRadius: cornerRadius).fill(.white.opacity(windows.isEmpty ? 0 : 0.08))
        }
        .onAppear { showReadyWindow() }
        .task(id: cover) { await showWindow(onto: cover) }
    }

    /// Turns the card's window to another cover, only once that cover's field is whole. When the card already
    /// shows one, that one has just become the page: it stays where it is, whole, and the new song's window fades
    /// in over it while the page's field spreads out of the card, so nothing of the page shows through on the
    /// way and the two changes are one. The one underneath goes once it is covered.
    ///
    /// History: at first the card went to a faint white, then plain colors, then the field, in the middle of the
    /// spread, which stuttered; then it waited 1.4 s and crossfaded, which showed the
    /// page through both halves of the fade, so it flickered, and came late.
    private func showWindow(onto cover: URL?) async {
        guard windows.last?.cover != cover || windows.isEmpty else { return }
        let pageIsWaiting = windows.isEmpty && !AmbientPlace.shared.fieldHasItsColors
        // As the player's page takes them (`nowPlaying`), or the window would be shaded for other words than the
        // page's and come out paler than the field the page turns into.
        let colors: ArtworkPalette?
        if let known = ArtworkPalette.cached(for: cover) {
            colors = known.nowPlaying
        } else {
            colors = await ArtworkPalette.load(from: cover)?.nowPlaying
        }
        guard !Task.isCancelled else { return }
        guard let colors, await AmbientWindow.prepare(artworkURL: cover), !Task.isCancelled else {
            if colors == nil, !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.3)) {
                    windows = []
                    self.colors = nil
                }
            }
            return
        }
        if pageIsWaiting {
            // On the first opening the page is one plain color for a moment. The card's colors come in with the page's
            // own: earlier, they stood on it like a mistake.
            for _ in 0..<60 where !AmbientPlace.shared.fieldHasItsColors {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
        let window = Window(cover: cover, colors: colors)
        // A song the listener went back from is on the page still and shrinks into this card: the card turns to it at
        // once, or it would stand in the middle of that field with another song's colors.
        let returns = AmbientPlace.shared.isReturning(song)
        let fade = reduceMotion ? 0.2 : returns ? 0.3 : (windows.isEmpty && !pageIsWaiting ? 0.6 : Self.turn)
        withAnimation(.easeInOut(duration: fade)) {
            // Skips faster than a fade leave at most the one being covered and the one covering it underneath.
            if windows.count > 2 { windows.removeFirst(windows.count - 2) }
            windows.removeAll { $0.cover == cover }
            windows.append(window)
            self.colors = colors
        }
        do { try await Task.sleep(for: .seconds(fade + 0.1)) } catch { return }
        // Covered now: the ones underneath go without a change anyone can see.
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            if let place = windows.lastIndex(of: window), place > 0 { windows.removeFirst(place) }
        }
    }

    /// The window from the card's first frame, when the page behind it has its colors and this cover's are ready.
    private func showReadyWindow() {
        guard windows.isEmpty, AmbientPlace.shared.fieldHasItsColors, AmbientWindow.isPrepared(artworkURL: cover),
            let colors = ArtworkPalette.cached(for: cover)?.nowPlaying
        else { return }
        windows = [Window(cover: cover, colors: colors)]
        self.colors = colors
    }
}
