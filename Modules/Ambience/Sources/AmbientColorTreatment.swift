import DesignSystem
import Foundation

enum AmbientColorTreatment {
    struct RGB: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double

        var lightness: Double { (maximum + minimum) / 2 }
        var chroma: Double { maximum - minimum }
        var saturation: Double { chroma / max(0.0001, 1 - abs(2 * lightness - 1)) }
        private var maximum: Double { max(red, green, blue) }
        private var minimum: Double { min(red, green, blue) }

        var luminance: Double {
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    static func deepened(_ color: RGB) -> RGB {
        let result = ArtworkPalette.nowPlayingBackground(red: color.red, green: color.green, blue: color.blue)
        return RGB(red: result.red, green: result.green, blue: result.blue)
    }

    static func paletteColors(from color: RGB) -> [RGB] {
        let base = deepened(color)
        return [
            base,
            adjusted(base, saturation: base.saturation, lightness: base.lightness * 0.93),
            adjusted(base, saturation: base.saturation, lightness: base.lightness * 0.8),
        ]
    }

    static func legibilityShade(from color: RGB, foregroundLuminance: Double) -> RGB {
        guard foregroundLuminance <= 0.18 else { return RGB(red: 0, green: 0, blue: 0) }
        let base = deepened(color)
        let saturation = color.chroma > 0.02 ? max(0.62, base.saturation) : base.saturation
        let minimum = min(1, max(0.55, 4.8 * (foregroundLuminance + 0.05) - 0.05))
        var lower = 0.0
        var upper = 1.0
        // A bright artwork hue keeps a light scrim colorful instead of washing it white.
        for _ in 0..<16 {
            let lightness = (lower + upper) / 2
            if adjusted(base, saturation: saturation, lightness: lightness).luminance < minimum {
                lower = lightness
            } else {
                upper = lightness
            }
        }
        return adjusted(base, saturation: saturation, lightness: upper)
    }

    private static func adjusted(_ color: RGB, saturation: Double, lightness: Double) -> RGB {
        let lightness = min(1, max(0, lightness))
        let chroma = (1 - abs(2 * lightness - 1)) * saturation
        guard color.chroma > 0.0001 else {
            return RGB(red: lightness, green: lightness, blue: lightness)
        }
        let minimum = min(color.red, color.green, color.blue)
        let scale = chroma / color.chroma
        let offset = lightness - chroma / 2
        return RGB(
            red: min(1, max(0, (color.red - minimum) * scale + offset)),
            green: min(1, max(0, (color.green - minimum) * scale + offset)),
            blue: min(1, max(0, (color.blue - minimum) * scale + offset))
        )
    }
}
