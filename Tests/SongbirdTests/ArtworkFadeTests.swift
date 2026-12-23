import Testing

#if canImport(DesignSystem)
import CoreGraphics
import SwiftUI
@testable import DesignSystem

struct ArtworkFadeTests {
    /// The whole cover above, less and less of it further down, and at its lower edge only the page behind it.
    @Test func theCoverShowsAboveAndThePageBelow() async throws {
        let context = try #require(
            CGContext(
                data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        let cover = ArtworkDecodedImage(try #require(context.makeImage()))
        let fade = try #require(await ArtworkFades.picture(of: cover)).image
        #expect(fade.width == fade.height)
        let data = try #require(fade.dataProvider?.data as Data?)
        func pixel(_ share: CGFloat) -> [Int] {
            let row = min(fade.height - 1, Int(share * CGFloat(fade.height)))
            let start = row * fade.bytesPerRow + fade.width / 2 * 4
            return data[start..<start + 4].map(Int.init)
        }
        #expect(pixel(0.02) == [255, 255, 255, 255])
        #expect(pixel(0.38)[3] == 255)
        #expect((90...165).contains(pixel(0.62)[3]))
        // Little enough of a white cover for white controls on it, and no edge at the end.
        #expect(pixel(0.72)[3] < 50)
        #expect(pixel(0.86)[3] == 0)
        #expect(pixel(0.99)[3] == 0)
    }
}
#endif
