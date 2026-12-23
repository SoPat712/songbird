import Testing

#if canImport(DesignSystem)
import CoreGraphics
import SwiftUI
@testable import DesignSystem

struct ArtworkFadeTests {
    /// A white cover going over into a dark page: nothing at the top, only softened picture and page color below.
    @Test func theCoverShowsAboveAndThePagesColorBelow() async throws {
        let context = try #require(
            CGContext(
                data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        let cover = ArtworkDecodedImage(try #require(context.makeImage()))
        let page = Color.Resolved(red: 0.1, green: 0.2, blue: 0.3)
        let fade = try #require(await ArtworkFades.picture(of: cover, color: page)).image
        #expect(fade.width == fade.height)
        let data = try #require(fade.dataProvider?.data as Data?)
        func pixel(_ share: CGFloat) -> [Int] {
            let row = min(fade.height - 1, Int(share * CGFloat(fade.height)))
            let start = row * fade.bytesPerRow + fade.width / 2 * 4
            return data[start..<start + 4].map(Int.init)
        }
        #expect(pixel(0.2)[3] == 0)
        #expect(pixel(0.33)[3] == 0)
        #expect((60...200).contains(pixel(0.52)[3]))
        #expect(pixel(0.75)[3] == 255)
        // Dark enough for white controls, and darker towards the edge.
        #expect(pixel(0.75)[0] < 140)
        #expect(pixel(0.98)[0] < pixel(0.75)[0])
        #expect(pixel(0.98)[2] > pixel(0.98)[0])
    }
}
#endif
