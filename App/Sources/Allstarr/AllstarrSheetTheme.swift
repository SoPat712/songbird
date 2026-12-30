import Ambience
import DesignSystem
import SwiftUI

private struct AllstarrSheetPaletteKey: EnvironmentKey {
    static let defaultValue = ArtworkPalette.nowPlayingFallback
}

extension EnvironmentValues {
    var allstarrSheetPalette: ArtworkPalette {
        get { self[AllstarrSheetPaletteKey.self] }
        set { self[AllstarrSheetPaletteKey.self] = newValue }
    }
}

struct SongTintedTheme: ViewModifier {
    /// Songbird's own purple, for a sheet that opens while no song is there to take colors from.
    static let songbirdPalette = ArtworkPalette(
        background: Color(red: 0.24, green: 0.19, blue: 0.43),
        primaryText: .white, secondaryText: .white.opacity(0.6), isDark: true
    ).nowPlaying

    /// How strong gray text is on these sheets. On glass over a cover's brightest colors 65 percent white had a contrast
    /// of 3.9; small text needs 4.5.
    static let grayText = 0.76

    let artworkURL: URL?
    var previewPalette: ArtworkPalette? = nil
    var fallbackPalette = ArtworkPalette.nowPlayingFallback
    var isPlaying = true
    var usesPresentationBackground = true
    var controlTint: Color? = nil
    var secondaryOpacity = Self.grayText
    var tertiaryOpacity = 0.5
    @State private var loadedPalette: ArtworkPalette?
    @State private var loadedURL: URL?

    private var palette: ArtworkPalette {
        // The cover's colors are usually sampled already (Now Playing did it), so the sheet opens in them.
        previewPalette ?? (loadedURL == artworkURL ? loadedPalette : nil)
            ?? ArtworkPalette.cached(for: artworkURL)?.nowPlaying ?? fallbackPalette
    }

    func body(content: Content) -> some View {
        let themed =
            content
            .environment(\.allstarrSheetPalette, palette)
            .environment(\.secondaryTextOpacity, secondaryOpacity)
            .foregroundStyle(
                palette.primaryText, palette.primaryText.opacity(secondaryOpacity),
                palette.primaryText.opacity(tertiaryOpacity)
            )
            .tint(controlTint ?? palette.primaryText)
        Group {
            if usesPresentationBackground {
                themed
                    .darkSheet()
                    .background {
                        if previewPalette != nil {
                            SongTintedBackground(artworkURL: artworkURL, palette: palette, isPlaying: isPlaying)
                        }
                    }
                    .presentationBackground {
                        SongTintedBackground(artworkURL: artworkURL, palette: palette, isPlaying: isPlaying)
                    }
            } else {
                themed.background {
                    SongTintedBackground(artworkURL: artworkURL, palette: palette, isPlaying: isPlaying)
                }
                .preferredColorScheme(.dark)
            }
        }
        .task(id: artworkURL) {
            guard previewPalette == nil else { return }
            let loaded = await ArtworkPalette.load(from: artworkURL)?.nowPlaying ?? fallbackPalette
            guard !Task.isCancelled else { return }
            loadedPalette = loaded
            loadedURL = artworkURL
        }
    }
}

/// The colors of a song's cover, moving, behind a whole sheet.
struct SongTintedBackground: View {
    let artworkURL: URL?
    let palette: ArtworkPalette
    let isPlaying: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency {
                palette.background
            } else {
                AmbientBackground(
                    artworkURL: artworkURL, palette: palette, isPlaying: isPlaying, dimming: 0.15,
                    legibilityRegion: CGRect(x: 0, y: 0, width: 1, height: 1)
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The colors of a song's cover, standing still, behind a card that lies on a page: a little lighter than the page,
/// which may show the same cover's colors or be black.
struct SongTintedCard: View {
    let artworkURL: URL?
    let palette: ArtworkPalette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            palette.background
            if !reduceTransparency {
                AmbientCard(artworkURL: artworkURL, palette: palette)
                    .id(artworkURL)
                    .transition(.opacity)
            }
            Color.white.opacity(0.07)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct AllstarrGlassCard: ViewModifier {
    let cornerRadius: CGFloat
    let usesGlass: Bool
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency || !usesGlass {
            content
                .background(
                    reduceTransparency ? palette.background : palette.primaryText.opacity(0.1),
                    in: .rect(cornerRadius: cornerRadius)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(palette.primaryText.opacity(0.24), lineWidth: 0.5)
                }
        } else {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        }
    }
}

extension View {
    func allstarrSheetTheme(artworkURL: URL?) -> some View {
        modifier(SongTintedTheme(artworkURL: artworkURL))
    }

    func allstarrGlassCard(cornerRadius: CGFloat, usesGlass: Bool = true) -> some View {
        modifier(AllstarrGlassCard(cornerRadius: cornerRadius, usesGlass: usesGlass))
    }

    func allstarrSheetPreview() -> some View {
        modifier(
            SongTintedTheme(
                artworkURL: nil,
                previewPalette: ArtworkPalette(
                    background: Color(red: 0.29, green: 0.06, blue: 0.14),
                    primaryText: .white, secondaryText: .white.opacity(0.65), isDark: true
                ).nowPlaying))
    }
}
