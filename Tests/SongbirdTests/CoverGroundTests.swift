import CoreGraphics
import Foundation
import Testing

@Suite("Cover ground") struct CoverGroundTests {
    /// Every fifth step of red, green and blue.
    private static let covers: [SIMD3<Float>] = {
        let steps = (0...5).map { Float($0) / 5 }
        return steps.flatMap { red in steps.flatMap { green in steps.map { SIMD3(red, green, $0) } } }
    }()

    @Test func whiteWordsReadOnEveryCard() {
        for cover in Self.covers {
            let shade = CoverGround.card.shade(cover)
            // The line under the name is white at 85 percent.
            let quiet = shade * 0.15 + 0.85
            #expect((Self.luminance(quiet) + 0.05) / (Self.luminance(shade) + 0.05) >= 4.5, "\(cover)")
        }
    }

    @Test(arguments: [true, false]) func thePageEndsInItsOwnColor(isDark: Bool) throws {
        let picture = try #require(CoverGround.page(isDark: isDark).picture(of: cover(red: 0.9, green: 0.3, blue: 0.1)))
        let rows = try pixels(of: picture)
        let page = isDark ? SIMD3<Float>(11, 11, 13) : SIMD3<Float>(255, 255, 255)
        let last = try #require(rows.last)
        #expect(last.allSatisfy { (($0 - page) * ($0 - page)).sum() <= 3 })
        let first = try #require(rows.first?.first)
        #expect(isDark ? first.x > page.x + 20 : first.y < page.y - 10)
    }

    /// Down the page the color changes by one step every few rows. Without noise each row is one color from side to side
    /// and the steps are lines across the screen.
    @Test func noiseHidesTheStepsDownThePage() throws {
        let picture = try #require(CoverGround.page(isDark: true).picture(of: cover(red: 0.2, green: 0.4, blue: 0.9)))
        let rows = try pixels(of: picture)
        let flat = rows.filter { row in Set(row.map(\.z)).count == 1 }
        #expect(flat.count < rows.count / 20)
    }

    private static func luminance(_ color: SIMD3<Float>) -> Float {
        func linear(_ part: Float) -> Float {
            part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.x) + 0.7152 * linear(color.y) + 0.0722 * linear(color.z)
    }

    private func cover(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return try #require(context.makeImage())
    }

    /// The picture's own bytes, row by row from the top.
    private func pixels(of picture: CGImage) throws -> [[SIMD3<Float>]] {
        let data = try #require(picture.dataProvider?.data as Data?)
        return (0..<picture.height).map { y in
            (0..<picture.width).map { x in
                let start = y * picture.bytesPerRow + x * 4
                return SIMD3(Float(data[start]), Float(data[start + 1]), Float(data[start + 2]))
            }
        }
    }
}
