import Testing

#if canImport(DesignSystem)
import CoreGraphics
import Foundation
@testable import DesignSystem

@Suite("Ground behind a page's header") struct ArtworkGroundTests {
    private typealias RGB = ArtworkColorMath.RGB

    /// Every fifth step of red, green and blue.
    private static let colors: [RGB] = {
        let steps = (0...5).map { Double($0) / 5 }
        return steps.flatMap { red in
            steps.flatMap { green in steps.map { RGB(red: red, green: green, blue: $0) } }
        }
    }()

    /// The least contrast of the page's black or white, at this strength, with one color of the ground over the page.
    private static func contrast(of strength: Double, on ground: RGB, isDark: Bool) -> Double {
        let ink = isDark ? 1.0 : 0.0
        func over(_ part: Double) -> Double { part * (1 - strength) + ink * strength }
        let text = RGB(red: over(ground.red), green: over(ground.green), blue: over(ground.blue))
        return ArtworkColorMath.contrastRatio(text, ground)
    }

    /// How strong what stands at this height of the ground is written.
    private static func strengths(_ shape: ArtworkGroundShape, at height: Double) -> [Double] {
        // Upright, only the clock and the buttons stand above and beside the cover; the facts come under it.
        shape == .upright && height < 0.6 ? [1] : [1, ArtworkGroundMath.quiet]
    }

    @Test(arguments: [ArtworkGroundShape.upright, .wide, .column], [false, true])
    func wordsReadOnEveryColor(shape: ArtworkGroundShape, isDark: Bool) {
        let page = isDark ? 0.0 : 1.0
        for color in Self.colors {
            for height in stride(from: 0.0, through: 1, by: 0.05) {
                let ground = ArtworkGroundMath.ground(color, isDark: isDark, lightest: shape.lightest(at: height))
                let opacity = shape.opacity(at: height)
                func over(_ part: Double) -> Double { part * opacity + page * (1 - opacity) }
                let shown = RGB(red: over(ground.red), green: over(ground.green), blue: over(ground.blue))
                for strength in Self.strengths(shape, at: height) {
                    let contrast = Self.contrast(of: strength, on: shown, isDark: isDark)
                    #expect(contrast >= 4.5, "\(color) at \(height)")
                }
            }
        }
    }

    /// Black beside white, and neon beside its opposite: what flows between them has to be as readable.
    @Test(arguments: [ArtworkGroundShape.upright, .wide, .column], [false, true])
    func wordsReadOnTheFinishedPicture(shape: ArtworkGroundShape, isDark: Bool) {
        let pairs: [(RGB, RGB)] = [
            (.black, .white), (RGB(red: 1, green: 1, blue: 0), RGB(red: 0, green: 0, blue: 1)),
            (RGB(red: 0, green: 1, blue: 0), RGB(red: 1, green: 0, blue: 1)),
        ]
        let side = 24
        let (width, height) = shape.pixels
        let page = isDark ? 0.0 : 1.0
        for (first, second) in pairs {
            let cover = (0..<side * side).map { index in
                (index / side / 6 + index % side / 6).isMultiple(of: 2) ? first : second
            }
            let bytes = ArtworkGroundMath.bitmap(of: cover, side: side, shape: shape, isDark: isDark)
            var least = 21.0
            for row in stride(from: 0, to: height, by: 3) {
                for column in stride(from: 0, to: width, by: 3) {
                    let start = (row * width + column) * 4
                    let rest = page * (1 - Double(bytes[start + 3]) / 255)
                    let shown = RGB(
                        red: Double(bytes[start]) / 255 + rest, green: Double(bytes[start + 1]) / 255 + rest,
                        blue: Double(bytes[start + 2]) / 255 + rest)
                    for strength in Self.strengths(shape, at: Double(row) / Double(height)) {
                        least = min(least, Self.contrast(of: strength, on: shown, isDark: isDark))
                    }
                }
            }
            #expect(least >= 4.5)
        }
    }

    /// The column's colors end under the songs beside it, whose quiet lines need the page's own ground.
    @Test func aColumnEndsBesideTheSongs() {
        let shape = ArtworkGroundShape.column
        let (width, height) = shape.pixels
        let bytes = ArtworkGroundMath.bitmap(
            of: Array(repeating: .white, count: 16 * 16), side: 16, shape: shape, isDark: true)
        let strengths = (0..<width).map { Int(bytes[$0 * 4 + 3]) }
        #expect(strengths[width / 2] == 255)
        #expect(strengths[width - 1] <= 1)
        // No step that could be seen as a line.
        #expect(zip(strengths, strengths.dropFirst()).allSatisfy { abs($0 - $1) <= 8 })
        #expect((0..<height).allSatisfy { bytes[($0 * width + width - 1) * 4 + 3] <= 1 })
    }

    @Test func aDarkPageHasADeepGroundAndALightOneAPale() {
        for color in Self.colors {
            #expect(ArtworkColorMath.relativeLuminance(ArtworkGroundMath.ground(color, isDark: true)) < 0.161)
            #expect(ArtworkColorMath.relativeLuminance(ArtworkGroundMath.ground(color, isDark: false)) > 0.559)
        }
    }

    @Test(arguments: [false, true]) func itKeepsTheCoversColor(isDark: Bool) {
        let red = ArtworkGroundMath.ground(RGB(red: 0.8, green: 0.2, blue: 0.3), isDark: isDark)
        #expect(red.red > red.blue && red.blue > red.green)
        let grey = ArtworkGroundMath.ground(RGB(red: 0.5, green: 0.5, blue: 0.5), isDark: isDark)
        #expect(abs(grey.red - grey.green) < 0.001 && abs(grey.green - grey.blue) < 0.001)
    }

    /// Solid under the bars, and nothing left at the foot: no line where it ends.
    @Test(arguments: [ArtworkGroundShape.upright, .wide, .column]) func itEndsInThePage(shape: ArtworkGroundShape) {
        let (width, height) = shape.pixels
        let bytes = ArtworkGroundMath.bitmap(
            of: Array(repeating: .white, count: 16 * 16), side: 16, shape: shape, isDark: true)
        func opacity(_ row: Int) -> Int { Int(bytes[(row * width + width / 2) * 4 + 3]) }
        #expect(opacity(0) == 255)
        #expect(opacity(height * 2 / 5) == 255)
        #expect(opacity(height - 1) <= 1)
        #expect(bytes.count == width * height * 4)
        // Premultiplied: no part is stronger than the pixel is opaque.
        #expect(
            stride(from: 0, to: bytes.count, by: 4).allSatisfy {
                max(bytes[$0], bytes[$0 + 1], bytes[$0 + 2]) <= bytes[$0 + 3]
            })
    }

    /// Between two of a screen's steps the pixels are partly the one and partly the other: no edge where a step begins.
    @Test func aStepOfTheScreenIsNoBand() {
        let cover = (0..<16 * 16).map { index -> RGB in
            let light = 0.2 + 0.05 * Double(index / 16) / 15
            return RGB(red: light, green: light, blue: light)
        }
        let shape = ArtworkGroundShape.upright
        let (width, _) = shape.pixels
        let bytes = ArtworkGroundMath.bitmap(of: cover, side: 16, shape: shape, isDark: true)
        let mixedRows = (0..<100).count { row in
            Set((0..<width).map { bytes[(row * width + $0) * 4] }).count > 1
        }
        #expect(mixedRows > 80)
    }

    @Test func fourCoversLieAsOnThePage() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        func cover(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            return try #require(context.makeImage())
        }
        let covers = [try cover(1, 0, 0), try cover(0, 1, 0), try cover(0, 0, 1), try cover(1, 1, 1)]
        let colors = try #require(ArtworkGrounds.colors(of: covers))
        let side = ArtworkGrounds.side
        func color(_ row: Int, _ column: Int) -> [Int] {
            let color = colors[row * side + column]
            return [color.red, color.green, color.blue].map { Int($0.rounded()) }
        }
        #expect(color(5, 5) == [1, 0, 0])
        #expect(color(5, side - 5) == [0, 1, 0])
        #expect(color(side - 5, 5) == [0, 0, 1])
        #expect(color(side - 5, side - 5) == [1, 1, 1])
    }
}
#endif
