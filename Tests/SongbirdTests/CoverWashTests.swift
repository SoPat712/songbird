import Foundation
import Testing

@Suite("Cover wash") struct CoverWashTests {
    private typealias RGB = (red: Double, green: Double, blue: Double)

    /// Every fifth step of red, green and blue.
    private static let covers: [RGB] = {
        let steps = (0...5).map { Double($0) / 5 }
        return steps.flatMap { red in steps.flatMap { green in steps.map { (red, green, $0) } } }
    }()

    private static func luminance(_ color: RGB) -> Double {
        func linear(_ part: Double) -> Double {
            part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    /// The header's quiet lines are black, or white in dark mode, at `CoverTint.quiet` of its strength.
    @Test(arguments: [false, true]) func theQuietLinesReadOnEveryCover(isDark: Bool) {
        for cover in Self.covers {
            let wash = CoverWash(red: cover.red, green: cover.green, blue: cover.blue, isDark: isDark)
            let ink = isDark ? 1.0 : 0.0
            func over(_ part: Double) -> Double { part * 0.3 + ink * 0.7 }
            let page = Self.luminance((wash.red, wash.green, wash.blue))
            let text = Self.luminance((over(wash.red), over(wash.green), over(wash.blue)))
            let contrast = (max(page, text) + 0.05) / (min(page, text) + 0.05)
            #expect(contrast >= 4.5, "\(cover)")
        }
    }

    /// White words on the panel over a mix's covers.
    @Test func whiteWordsReadOnEveryPanel() {
        for cover in Self.covers {
            let panel = CoverWash.panel(red: cover.red, green: cover.green, blue: cover.blue)
            let contrast = 1.05 / (Self.luminance((panel.red, panel.green, panel.blue)) + 0.05)
            #expect(contrast >= 5.5, "\(cover)")
        }
    }

    @Test func itKeepsTheCoversHue() {
        let pink = CoverWash(red: 0.96, green: 0.6, blue: 0.74, isDark: false)
        #expect(pink.red > pink.blue && pink.blue > pink.green)
        let night = CoverWash(red: 0.96, green: 0.6, blue: 0.74, isDark: true)
        #expect(night.red > night.blue && night.blue > night.green)
    }

    @Test(arguments: [0.0, 0.5, 1.0]) func aCoverWithoutColorHasAGreyWash(level: Double) {
        let wash = CoverWash(red: level, green: level, blue: level, isDark: false)
        #expect(wash.red == wash.green && wash.green == wash.blue)
    }
}
