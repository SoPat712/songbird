import SwiftUI

extension ArtworkPalette {
    /// White text over the cover's hue, deepened for Now Playing without lifting dark artwork.
    public var nowPlaying: ArtworkPalette {
        let source = background.resolve(in: EnvironmentValues())
        let color = Self.nowPlayingBackground(
            red: Double(source.red), green: Double(source.green), blue: Double(source.blue)
        )
        return ArtworkPalette(
            background: Color(.sRGB, red: color.red, green: color.green, blue: color.blue),
            primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
        )
    }

    /// How much closer to solid small text comes on this ground (`dimmedColorLift`). See-through white is made for dark
    /// covers: over the lightest grounds the player has, the times and the artist fell to a contrast of 3.3.
    public var smallTextLift: Double {
        guard isDark else { return 0 }
        let ground = background.resolve(in: EnvironmentValues())
        let luminance = ArtworkColorMath.relativeLuminance(
            .init(red: Double(ground.red), green: Double(ground.green), blue: Double(ground.blue)))
        return min(1, max(0, (luminance - 0.03) / 0.06)) * 0.4
    }

    /// A deep, slightly cool neutral for Now Playing without artwork.
    public static var nowPlayingFallback: ArtworkPalette {
        ArtworkPalette(
            background: Color(.sRGB, red: 0.065, green: 0.075, blue: 0.085),
            primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
        )
    }

    /// A translucent white fill calculated against the dark artwork palette, rather than opaque gray.
    /// 1.22:1 makes decorative placeholders visible without competing with real text. The moving
    /// background still shows through; the shared masked shimmer adds only a restrained highlight.
    public static func nowPlayingPlaceholder(on background: Color) -> Color {
        .white.opacity(nowPlayingPlaceholderOpacity(on: background))
    }

    /// The white fill's strength for `nowPlayingPlaceholder(on:)`, for placeholders that draw it themselves.
    public static func nowPlayingPlaceholderOpacity(on background: Color) -> Double {
        let resolved = background.resolve(in: EnvironmentValues())
        let base = ArtworkColorMath.RGB(
            red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue)
        )
        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let alpha = (low + high) / 2
            let mixed = ArtworkColorMath.RGB(
                red: base.red + (1 - base.red) * alpha,
                green: base.green + (1 - base.green) * alpha,
                blue: base.blue + (1 - base.blue) * alpha
            )
            if ArtworkColorMath.contrastRatio(base, mixed) < 1.22 { low = alpha } else { high = alpha }
        }
        return high
    }

    /// Tone-maps sRGB components for the palette and moving artwork, preserving HSL hue.
    /// Colorful sources retain at least 65% saturation; luminance is at most 0.10.
    /// Sources already below that ceiling keep their luminance, including near-black artwork.
    /// Light sources without color become `neutralBackdrop`.
    public static func nowPlayingBackground(
        red: Double, green: Double, blue: Double
    ) -> (red: Double, green: Double, blue: Double) {
        func channel(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
        let source = ArtworkColorMath.RGB(red: channel(red), green: channel(green), blue: channel(blue))
        let maximum = max(source.red, source.green, source.blue)
        let minimum = min(source.red, source.green, source.blue)
        let chroma = maximum - minimum
        let lightness = (maximum + minimum) / 2
        let sourceSaturation = min(1, chroma / max(0.0001, 1 - abs(2 * lightness - 1)))
        // Weak chroma in a tinted white should stay neutral after deepening.
        let colorful = chroma > 0.06 && sourceSaturation >= 0.12
        let saturation = colorful ? max(0.65, sourceSaturation) : min(0.08, sourceSaturation)
        let luminance = ArtworkColorMath.relativeLuminance(source)
        // A light cover with no color of its own, a white or grey one, has nothing to deepen: it came out a flat
        // mid grey. It gets charcoal, close to the app's own dark pages, and the cover stands out against it.
        if !colorful, luminance > 0.10 { return neutralBackdrop }
        if luminance <= 0.10, !colorful || saturation == sourceSaturation {
            return (source.red, source.green, source.blue)
        }
        let target = luminance <= 0.10 ? luminance : 0.075 + 0.02 * luminance
        var lower = 0.0
        var upper = 1.0
        // Solve HSL lightness against linear luminance; black mixing would dull peach and pink.
        for _ in 0..<24 {
            let candidate = nowPlayingColor(source, saturation: saturation, lightness: (lower + upper) / 2)
            if ArtworkColorMath.relativeLuminance(candidate) > target {
                upper = (lower + upper) / 2
            } else {
                lower = (lower + upper) / 2
            }
        }
        let result = nowPlayingColor(source, saturation: saturation, lightness: lower)
        return (result.red, result.green, result.blue)
    }

    /// The cover's color, light enough for large symbols on `nowPlaying` and for dark ones on top of it. Close to white
    /// for a cover without a color of its own.
    public var bright: Color {
        let source = background.resolve(in: EnvironmentValues())
        let color = Self.brightColor(
            red: Double(source.red), green: Double(source.green), blue: Double(source.blue))
        return Color(.sRGB, red: color.red, green: color.green, blue: color.blue)
    }

    /// Keeps the hue of sRGB components and brings their luminance to 0.6.
    public static func brightColor(
        red: Double, green: Double, blue: Double
    ) -> (red: Double, green: Double, blue: Double) {
        func channel(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
        let source = ArtworkColorMath.RGB(red: channel(red), green: channel(green), blue: channel(blue))
        let maximum = max(source.red, source.green, source.blue)
        let minimum = min(source.red, source.green, source.blue)
        let chroma = maximum - minimum
        let saturation = min(1, chroma / max(0.0001, 1 - abs(maximum + minimum - 1)))
        // The hue of a nearly grey or black cover is chance.
        guard chroma > 0.06, saturation >= 0.12 else { return neutralBright }
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<24 {
            let middle = (lower + upper) / 2
            let candidate = nowPlayingColor(source, saturation: min(0.9, max(0.55, saturation)), lightness: middle)
            if ArtworkColorMath.relativeLuminance(candidate) > 0.6 { upper = middle } else { lower = middle }
        }
        let result = nowPlayingColor(source, saturation: min(0.9, max(0.55, saturation)), lightness: lower)
        return (result.red, result.green, result.blue)
    }

    private static let neutralBright = (red: 0.9, green: 0.91, blue: 0.92)

    /// The background for a light cover that has no color of its own.
    public static let neutralBackdrop = (red: 0.18, green: 0.19, blue: 0.20)

    private static func nowPlayingColor(
        _ source: ArtworkColorMath.RGB, saturation: Double, lightness: Double
    ) -> ArtworkColorMath.RGB {
        let minimum = min(source.red, source.green, source.blue)
        let sourceChroma = max(source.red, source.green, source.blue) - minimum
        guard sourceChroma > 0.0001 else {
            return ArtworkColorMath.RGB(red: lightness, green: lightness, blue: lightness)
        }
        let chroma = (1 - abs(2 * lightness - 1)) * saturation
        let scale = chroma / sourceChroma
        let offset = lightness - chroma / 2
        return ArtworkColorMath.RGB(
            red: min(1, max(0, (source.red - minimum) * scale + offset)),
            green: min(1, max(0, (source.green - minimum) * scale + offset)),
            blue: min(1, max(0, (source.blue - minimum) * scale + offset))
        )
    }
}
