import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import DesignSystem
import SwiftUI

/// What the words stand on: the cover's colors where the cover has them, run into each other and as dark as the
/// player's own background, so white can be read on every cover.
enum LyricsPictureGround {
    private static let columns = 4
    private static let rows = 5

    static func image(cover: CGImage?, palette: ArtworkPalette, size: CGSize) -> CGImage? {
        let base = palette.background.resolve(in: EnvironmentValues())
        let color = (red: Double(base.red), green: Double(base.green), blue: Double(base.blue))
        let cells = cover.flatMap(cells) ?? Array(repeating: color, count: columns * rows)
        let bytes = cells.flatMap { cell -> [UInt8] in
            let deep = ArtworkPalette.nowPlayingBackground(red: cell.red, green: cell.green, blue: cell.blue)
            // Half the cover's main color keeps a colorful cover from ending up a rainbow.
            return [(deep.red + color.red) / 2, (deep.green + color.green) / 2, (deep.blue + color.blue) / 2, 1]
                .map { UInt8(($0 * 255).rounded()) }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let cell = size.width / CGFloat(columns)
        let colors = CIImage(
            bitmapData: Data(bytes), bytesPerRow: columns * 4, size: CGSize(width: columns, height: rows),
            format: .RGBA8, colorSpace: space
        )
        .samplingNearest()
        .transformed(by: CGAffineTransform(scaleX: cell, y: size.height / CGFloat(rows)))
        .clampedToExtent()
        .applyingGaussianBlur(sigma: cell * 0.7)
        // So few colors over so many pixels show as steps without it.
        let dither = CIFilter.dither()
        dither.inputImage = colors
        dither.intensity = 0.003
        guard let output = dither.outputImage else { return nil }
        return CIContext(options: [.cacheIntermediates: false])
            .createCGImage(output, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: space)
    }

    /// The cover's colors in a few large cells, from the top left.
    private static func cells(of cover: CGImage) -> [(red: Double, green: Double, blue: Double)]? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(cover, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: columns * rows * 4)
        return (0..<columns * rows).map { index in
            let pixel = pixels + index * 4
            return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
        }
    }
}
