import CoreGraphics
import Foundation
import Testing

@testable import DesignSystem

/// Which color a page's top buttons take on a cover, from the part of it behind them.
struct ArtworkSidesTests {
    /// A cover of 80 by 80 points whose eighths, from the top, are black or white; the middle third is the other one.
    private func cover(white eighths: Set<Int>) throws -> ArtworkPalette {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for eighth in 0..<8 {
            let isWhite = eighths.contains(eighth)
            context.setFillColor(gray: isWhite ? 1 : 0, alpha: 1)
            // The context counts from the bottom.
            context.fill(CGRect(x: 0, y: 70 - eighth * 10, width: 80, height: 10))
            context.setFillColor(gray: isWhite ? 0 : 1, alpha: 1)
            context.fill(CGRect(x: 32, y: 70 - eighth * 10, width: 16, height: 10))
        }
        let image = try #require(context.makeImage())
        return try #require(ArtworkDecoder.palette(from: image))
    }

    private func dark(_ palette: ArtworkPalette) -> [Bool] { (0..<8).map(palette.isDark(inEighth:)) }

    @Test func everyPartOfACoverIsJudgedByItself() throws {
        #expect(dark(try cover(white: [1, 4])) == [true, false, true, true, false, true, true, true])
    }

    @Test func fourCoversAreJudgedAsTheyAreDrawn() throws {
        let white = try cover(white: Set(0..<8))
        let black = try cover(white: [])
        let mosaic = try #require(ArtworkPalette.mosaic([black, black, white, white]))
        #expect(dark(mosaic) == [true, true, true, true, false, false, false, false])
        #expect(mosaic.background == black.background)
    }

    @Test func aCoverThatDidNotLoadCountsForNothing() throws {
        let white = try cover(white: Set(0..<8))
        let mosaic = try #require(ArtworkPalette.mosaic([nil, white, white, nil]))
        #expect(dark(mosaic).allSatisfy { !$0 })
        #expect(ArtworkPalette.mosaic([nil, nil, nil, nil]) == nil)
    }
}
