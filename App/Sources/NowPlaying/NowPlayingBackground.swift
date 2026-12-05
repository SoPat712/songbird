import Ambience
import DesignSystem
import SwiftUI

/// The palette-backed ambience used by the standalone Now Playing previews.
struct NowPlayingBackground: View {
    let palette: ArtworkPalette?
    var dimming: Double = 0.28

    var body: some View {
        AmbientBackground(artworkURL: nil, palette: palette, dimming: dimming, levels: debugLevels)
    }

    private var debugLevels: (any AmbientLevelSource)? {
        #if DEBUG
        DebugBeatLevels.requested
        #else
        nil
        #endif
    }
}

/// The dismissal handle shared by the Now Playing modes and queue.
struct NowPlayingGrabber: View {
    let color: Color
    let dismiss: @MainActor () -> Void
    var handleWidth: CGFloat = 44

    /// How far the phone's portrait handle sits above its slot: close under the status bar, as in Apple Music.
    static let portraitRaise: CGFloat = 12

    var body: some View {
        Button(action: dismiss) {
            Capsule()
                .fill(color.opacity(0.45))
                .frame(width: handleWidth, height: 5)
                .frame(width: 72, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Now Playing")
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if value.translation.height > 40 { dismiss() }
                }
        )
    }
}
