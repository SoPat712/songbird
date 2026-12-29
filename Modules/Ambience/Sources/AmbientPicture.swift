import CoreGraphics
import Foundation

/// Four colors that run into one another, for a field with no cover to take its colors from.
public struct AmbientPicture: Sendable {
    /// Its place among the covers whose prepared fields are kept, so the next page opens on it at once.
    let url: URL?
    let image: CGImage?

    /// - Parameters:
    ///   - name: Tells its field apart from others'.
    ///   - corners: The colors at the top left, top right, bottom left and bottom right, as 0xRRGGBB.
    public init(name: String, corners: (UInt32, UInt32, UInt32, UInt32)) {
        url = URL(string: "ambient-picture:\(name)")
        image = Self.draw(corners)
    }

    private static func draw(_ corners: (UInt32, UInt32, UInt32, UInt32)) -> CGImage? {
        let side = 48
        func channels(_ color: UInt32) -> SIMD3<Double> {
            SIMD3(Double(color >> 16 & 0xFF), Double(color >> 8 & 0xFF), Double(color & 0xFF))
        }
        let top = (channels(corners.0), channels(corners.1))
        let bottom = (channels(corners.2), channels(corners.3))
        var bytes: [UInt8] = []
        bytes.reserveCapacity(side * side * 4)
        for row in 0..<side {
            for column in 0..<side {
                let across = eased(Double(column) / Double(side - 1))
                let down = eased(Double(row) / Double(side - 1))
                let upper = top.0 + (top.1 - top.0) * across
                let lower = bottom.0 + (bottom.1 - bottom.0) * across
                let color = upper + (lower - upper) * down
                bytes += [UInt8(color.x.rounded()), UInt8(color.y.rounded()), UInt8(color.z.rounded()), 255]
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(bytes) as CFData)
        else { return nil }
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
            shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// Each color keeps a part of its corner to itself.
    private static func eased(_ value: Double) -> Double { value * value * (3 - 2 * value) }
}
