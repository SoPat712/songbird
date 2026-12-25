import Ambience
import DesignSystem
import SwiftUI

/// The song's Now Playing field behind a card: the same palette, darkening and motion.
struct SearchArtworkCard<Content: View>: View {
    let artworkURL: URL?
    var previewPalette: ArtworkPalette? = nil
    @ViewBuilder let content: (Color) -> Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var loadedURL: URL?
    @State private var loadedPalette: ArtworkPalette?

    private var palette: ArtworkPalette? {
        previewPalette ?? (loadedURL == artworkURL ? loadedPalette : nil)
    }

    var body: some View {
        content(palette?.primaryText ?? .primary)
            // White words on the cover's deep colors: the service marks beside them take the dark look as well, or
            // they are black on it.
            .environment(\.colorScheme, palette == nil ? colorScheme : .dark)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    Color(.secondarySystemBackground)
                    if let palette {
                        // The song's own Now Playing field, moving as it does there, in place of a still gradient
                        // of its main color.
                        if reduceTransparency || previewPalette != nil {
                            RadialGradient(
                                colors: [
                                    palette.background,
                                    palette.background.opacity(0.85),
                                    palette.background.opacity(0.65),
                                ],
                                center: .topLeading, startRadius: 0, endRadius: 420
                            )
                            .transition(.opacity)
                        } else {
                            AmbientBackground(
                                artworkURL: artworkURL, palette: palette, isPlaying: !reduceMotion, dimming: 0.15,
                                legibilityRegion: CGRect(x: 0, y: 0, width: 1, height: 1)
                            )
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .transition(.opacity)
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: SongbirdRadius.card))
            .task(id: artworkURL) {
                guard previewPalette == nil else { return }
                let loaded = await ArtworkPalette.load(from: artworkURL)?.nowPlaying
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : SongbirdMotion.quick) {
                    loadedURL = artworkURL
                    loadedPalette = loaded
                }
            }
    }
}
