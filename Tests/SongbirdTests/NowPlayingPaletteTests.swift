import Testing

#if canImport(DesignSystem)
import DesignSystem
import Foundation
import SwiftUI

struct NowPlayingPaletteTests {
    /// Dark symbols lie on it and it lies on the deep color, whatever the cover.
    @Test func theBrightColorReadsOnTheDeepOneAndUnderDarkSymbols() {
        for (red, green, blue) in [
            (0.06, 0.4, 0.44), (0.9, 0.1, 0.1), (0.1, 0.1, 0.8), (1, 0.85, 0.2), (0, 0, 0), (1, 1, 1), (0.5, 0.5, 0.5),
            (0.02, 0.05, 0.12),
        ] {
            let cover = ArtworkPalette(
                background: Color(.sRGB, red: red, green: green, blue: blue), primaryText: .white,
                secondaryText: .white, isDark: true)
            let bright = Metrics(cover.bright).luminance
            let deep = Metrics(cover.nowPlaying.background).luminance
            #expect((bright + 0.05) / (deep + 0.05) >= 4)
            #expect((bright + 0.05) / 0.055 >= 10)
        }
    }

    @Test func theBrightColorKeepsTheCoversHue() {
        let teal = ArtworkPalette.brightColor(red: 0.06, green: 0.4, blue: 0.44)
        #expect(teal.blue > teal.green && teal.green > teal.red + 0.1)
        let grey = ArtworkPalette.brightColor(red: 0.5, green: 0.52, blue: 0.5)
        #expect(abs(grey.red - grey.blue) < 0.05)
    }

    /// "No lyrics for this song" at 0.6 is the faintest text there is. 4.5 is what small text needs to be read; without
    /// the lift a blue or violet cover left it at 3.2.
    @Test(arguments: (0..<24).map { Double($0) / 24 })
    func smallTextReadsOverACoverOfAnyColor(hue: Double) {
        for (saturation, brightness) in [(1.0, 1.0), (1, 0.6), (0.7, 1), (0.4, 0.9), (0.1, 1)] {
            let cover = ArtworkPalette(
                background: Color(hue: hue, saturation: saturation, brightness: brightness), primaryText: .white,
                secondaryText: .white, isDark: true)
            let palette = cover.nowPlaying
            let ground = Metrics(palette.background)
            let opacity = 0.6 + 0.4 * palette.smallTextLift
            func over(_ channel: Double) -> Double { channel + (1 - channel) * opacity }
            let text = Metrics(
                Color(.sRGB, red: over(ground.red), green: over(ground.green), blue: over(ground.blue)))
            #expect((text.luminance + 0.05) / (ground.luminance + 0.05) >= 4.5)
        }
    }

    @Test func smallTextStaysAsItIsOverDarkCovers() {
        #expect(ArtworkPalette.nowPlayingFallback.smallTextLift == 0)
    }

    @Test func autoplayPlaceholderHasSubtleCalculatedContrast() {
        for background in [
            Color.black, Color(red: 0.5, green: 0.1, blue: 0.08), Color(red: 0.07, green: 0.08, blue: 0.1),
        ] {
            let base = Metrics(background)
            let tint = Metrics(ArtworkPalette.nowPlayingPlaceholder(on: background))
            let mixed = Metrics(
                Color(
                    .sRGB,
                    red: base.red * (1 - tint.opacity) + tint.red * tint.opacity,
                    green: base.green * (1 - tint.opacity) + tint.green * tint.opacity,
                    blue: base.blue * (1 - tint.opacity) + tint.blue * tint.opacity))
            let ratio = (mixed.luminance + 0.05) / (base.luminance + 0.05)
            #expect(abs(ratio - 1.22) < 0.001)
            #expect(tint.opacity > 0 && tint.opacity < 0.2)
        }
    }

    struct Sample: Sendable, CustomStringConvertible {
        let name: String
        let red: Double
        let green: Double
        let blue: Double
        let colorful: Bool

        var description: String { name }
        var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    }

    @Test(arguments: [
        Sample(name: "Light peach", red: 1, green: 0.78, blue: 0.64, colorful: true),
        Sample(name: "Pastel pink", red: 0.96, green: 0.70, blue: 0.82, colorful: true),
        Sample(name: "Saturated blue", red: 0.08, green: 0.32, blue: 0.98, colorful: true),
        Sample(name: "Near-white", red: 0.985, green: 0.975, blue: 0.955, colorful: false),
        Sample(name: "Near-black", red: 0.018, green: 0.012, blue: 0.016, colorful: false),
    ])
    func deepBackgroundWithWhiteText(sample: Sample) {
        let source = ArtworkPalette(
            background: sample.color, primaryText: .black, secondaryText: .black.opacity(0.6), isDark: false
        )
        let palette = source.nowPlaying
        let original = Metrics(sample.color)
        let background = Metrics(palette.background)
        let primary = Metrics(palette.primaryText)
        let secondary = Metrics(palette.secondaryText)

        // The 0.03 floor yields to the requirement that already-dark artwork is never lifted, and to the charcoal
        // a light cover without color gets, which sits a hair under it.
        let isCharcoal = !sample.colorful && original.luminance > 0.10
        #expect(background.luminance >= min(isCharcoal ? 0.029 : 0.03, original.luminance) - 0.000001)
        if isCharcoal {
            #expect(
                abs(background.red - 0.18) < 0.001 && abs(background.green - 0.19) < 0.001
                    && abs(background.blue - 0.20) < 0.001)
        }
        #expect(background.luminance <= 0.10)
        #expect(1.05 / (background.luminance + 0.05) >= 7)
        #expect(palette.isDark)
        #expect(primary.red == 1 && primary.green == 1 && primary.blue == 1 && primary.opacity == 1)
        #expect(secondary.red == 1 && secondary.green == 1 && secondary.blue == 1)
        #expect(abs(secondary.opacity - 0.7) < 0.000001)
        // Charcoal has a hue of its own, by design: it is what a cover without color gets.
        if !isCharcoal, let originalHue = original.hue, let backgroundHue = background.hue {
            let difference = abs(originalHue - backgroundHue)
            #expect(min(difference, 360 - difference) <= 10)
        }
        if sample.colorful {
            #expect(background.saturation >= 0.40)
            #expect(background.saturation >= original.saturation - 0.000001)
        } else {
            #expect(background.chroma <= 0.06)
        }
        if original.luminance < 0.03 {
            #expect(background.luminance <= original.luminance + 0.000001)
        }

        let repeated = Metrics(palette.nowPlaying.background)
        #expect(abs(repeated.red - background.red) < 0.000001)
        #expect(abs(repeated.green - background.green) < 0.000001)
        #expect(abs(repeated.blue - background.blue) < 0.000001)
    }

    @Test func darkArtworkKeepsItsLuminanceAndHue() {
        let source = Color(.sRGB, red: 0.16, green: 0.24, blue: 0.11)
        let palette = ArtworkPalette(
            background: source, primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
        ).nowPlaying
        let original = Metrics(source)
        let background = Metrics(palette.background)
        #expect(original.luminance < 0.10)
        #expect(abs(background.luminance - original.luminance) < 0.000001)
        #expect(abs((background.hue ?? 0) - (original.hue ?? 0)) <= 10)
        #expect(background.saturation >= 0.40)
    }

    @Test func missingArtworkUsesADeepNeutral() {
        let palette = ArtworkPalette.nowPlayingFallback
        let background = Metrics(palette.background)
        #expect(background.luminance < 0.03)
        #expect(background.chroma < 0.03)
        #expect(background.blue > background.red)
        #expect(palette.primaryText == .white)
        #expect(palette.secondaryText == .white.opacity(0.7))
        #expect(palette.isDark)
    }

    private struct Metrics {
        let red: Double
        let green: Double
        let blue: Double
        let opacity: Double

        init(_ color: Color) {
            let resolved = color.resolve(in: EnvironmentValues())
            red = Double(resolved.red)
            green = Double(resolved.green)
            blue = Double(resolved.blue)
            opacity = Double(resolved.opacity)
        }

        var chroma: Double { max(red, green, blue) - min(red, green, blue) }
        var saturation: Double {
            let lightness = (max(red, green, blue) + min(red, green, blue)) / 2
            return chroma / max(0.0001, 1 - abs(2 * lightness - 1))
        }
        var luminance: Double {
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        var hue: Double? {
            guard chroma > 0.0001 else { return nil }
            let maximum = max(red, green, blue)
            let sector: Double
            if maximum == red {
                sector = (green - blue) / chroma
            } else if maximum == green {
                sector = (blue - red) / chroma + 2
            } else {
                sector = (red - green) / chroma + 4
            }
            return (sector * 60 + 360).truncatingRemainder(dividingBy: 360)
        }
    }
}
#else
@Test(.disabled("DesignSystem is iOS-only and is not a dependency of the native macOS test target."))
func nowPlayingPaletteNeedsNativeTestTargetAccess() {}
#endif
