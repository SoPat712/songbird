import DesignSystem
import SwiftUI

/// A still artwork gradient using the same palette and darkening as Now Playing.
struct SearchArtworkCard<Content: View>: View {
    let artworkURL: URL?
    var previewPalette: ArtworkPalette? = nil
    @ViewBuilder let content: (Color) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedURL: URL?
    @State private var loadedPalette: ArtworkPalette?

    private var palette: ArtworkPalette? {
        previewPalette ?? (loadedURL == artworkURL ? loadedPalette : nil)
    }

    var body: some View {
        content(palette?.primaryText ?? .primary)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    Color(.secondarySystemBackground)
                    if let palette {
                        RadialGradient(
                            colors: [
                                palette.background,
                                palette.background.opacity(0.85),
                                palette.background.opacity(0.65),
                            ],
                            center: .topLeading, startRadius: 0, endRadius: 420
                        )
                        .transition(.opacity)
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
