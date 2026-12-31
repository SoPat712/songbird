import CoreGraphics
import DesignSystem
import Foundation
import ImageIO
import LyricsKit
import SwiftUI
import Testing

struct LyricsPictureTests {
    private static let palette = ArtworkPalette(
        background: Color(.sRGB, red: 0.96, green: 0.94, blue: 0.9), primaryText: .black, secondaryText: .black,
        isDark: false
    ).nowPlaying

    private func picture(
        _ texts: [String], hasCover: Bool = true, layout: LyricsPicture.Layout = .words
    ) -> LyricsPicture {
        let lines = texts.enumerated().map { LyricLine(id: $0.offset, start: nil, end: nil, text: $0.element) }
        return LyricsPicture(
            title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren",
            lines: LyricsPictureLine.lines(of: Lyrics(timing: .plain, lines: lines)), hasCover: hasCover, layout: layout
        )
    }

    /// A cover of four colors, one in each corner.
    private func cover(_ colors: [(CGFloat, CGFloat, CGFloat)]) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (index, color) in colors.enumerated() {
            context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
            context.fill(CGRect(x: index % 2 * 32, y: index / 2 * 32, width: 32, height: 32))
        }
        return try #require(context.makeImage())
    }

    private func brightestLuminance(of image: CGImage) throws -> Double {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
        let linear = (0...255).map { value -> Double in
            let channel = Double(value) / 255
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return stride(from: 0, to: image.width * image.height * 4, by: 4 * 97).reduce(0) { brightest, offset in
            max(
                brightest,
                0.2126 * linear[Int(bytes[offset])] + 0.7152 * linear[Int(bytes[offset + 1])]
                    + 0.0722 * linear[Int(bytes[offset + 2])])
        }
    }

    @Test(arguments: [
        [(1, 1, 1), (1, 1, 1), (1, 1, 1), (1, 1, 1)], [(1, 1, 0), (0, 1, 0), (0, 1, 1), (1, 0.9, 0.9)],
        [(0, 0, 0), (0.02, 0, 0), (0, 0, 0), (0.1, 0.1, 0.1)],
    ])
    func everyCoverLeavesAGroundForWhiteText(_ colors: [(CGFloat, CGFloat, CGFloat)]) throws {
        let ground = try #require(
            LyricsPictureGround.image(cover: cover(colors), palette: Self.palette, size: LyricsPicture.size))
        // 4.5 to 1 for the quietest text, the artist's name.
        #expect(try brightestLuminance(of: ground) < 0.115)
    }

    @Test func aFewLinesFitAndAWallOfTextDoesNot() {
        let short = Array(repeating: "Count the bridges back to you", count: 6)
        #expect(picture(short).fits)
        #expect(picture(short, layout: .cover).fits)
        // Two rows each at the smallest size, still easy to read. The large cover leaves no room for that.
        let line = "And I will tell the river that I carried it as far as anybody could before the snow"
        let long = Array(repeating: line, count: 6)
        #expect(picture(long).fits)
        #expect(!picture(long, layout: .cover).fits)
        #expect(!picture(long.map { $0 + " came down and covered every road behind me" }).fits)
        #expect(picture([Array(repeating: line, count: 8).joined(separator: " ")]).fits)
    }

    @Test func thePictureHoldsNothingButThePicture() throws {
        let ground = try #require(
            LyricsPictureGround.image(cover: nil, palette: .nowPlayingFallback, size: LyricsPicture.size))
        let image = try #require(picture(["Two moons over Ohio"]).image(cover: nil, ground: ground))
        let data = try #require(LyricsPicture.png(of: image))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == image.width)
        #expect(CGSize(width: image.width, height: image.height) == LyricsPicture.size)

        var chunks: Set<String> = []
        var offset = 8
        while offset + 8 <= data.count {
            let length = data[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            try chunks.insert(#require(String(bytes: data[offset + 4..<offset + 8], encoding: .utf8)))
            offset += length + 12
        }
        #expect(chunks.contains("IDAT"))
        // Size, colors, pixels and the end; no text, no date, no place.
        #expect(chunks.isSubset(of: ["IHDR", "sRGB", "iCCP", "cICP", "gAMA", "cHRM", "IDAT", "IEND"]))
    }
}
