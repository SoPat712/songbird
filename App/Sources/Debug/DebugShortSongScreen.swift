#if DEBUG
import DesignSystem
import SwiftUI

/// `fixture-short-song:<seconds>`: the playing position of a short song, again and again. The upper bar only takes the
/// position as the player reports it, ten times a second; the lower one runs with the song as well. Below, the play
/// and pause symbols as faint as the sideways controls get.
struct DebugShortSongScreen: View {
    let length: TimeInterval
    @State private var began = Date.now

    var body: some View {
        TimelineView(.periodic(from: began, by: 0.1)) { context in
            let elapsed = context.date.timeIntervalSince(began).truncatingRemainder(dividingBy: length)
            VStack(spacing: 40) {
                bar(elapsed, runs: nil)
                bar(elapsed, runs: length)
                HStack(spacing: 40) {
                    PlayPauseGlyph(isPlaying: false, size: 60)
                    PlayPauseGlyph(isPlaying: true, size: 60)
                }
                .foregroundStyle(.white.opacity(0.34))
            }
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .preferredColorScheme(.dark)
    }

    private func bar(_ elapsed: TimeInterval, runs: TimeInterval?) -> some View {
        NowPlayingScrubberBarLayers(fraction: elapsed / length, loaded: [], color: .white, runs: runs)
            .frame(height: 6)
    }
}
#endif
