import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

enum ArtworkDecoder {
    static func image(from data: Data, pixelSize: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func palette(from image: CGImage) -> ArtworkPalette? {
        let side = 40
        let bytesPerRow = side * 4
        var bytes = [UInt8](repeating: 0, count: side * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                )
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var pixels: [ArtworkColorMath.Pixel] = []
        // On a phone the status bar covers the upper sixth of a cover as wide as the screen.
        var top: (light: Double, weight: Double) = (0, 0)
        pixels.reserveCapacity(side * side)
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let alpha = Double(bytes[offset + 3]) / 255
            guard alpha > 0 else { continue }
            // The bitmap is premultiplied; recover the artwork's color before counting it.
            let divisor = 255 * alpha
            let color = ArtworkColorMath.RGB(
                red: min(1, Double(bytes[offset]) / divisor),
                green: min(1, Double(bytes[offset + 1]) / divisor),
                blue: min(1, Double(bytes[offset + 2]) / divisor)
            )
            pixels.append(ArtworkColorMath.Pixel(color: color, alpha: alpha))
            if offset < side / 6 * bytesPerRow {
                top.light += ArtworkColorMath.relativeLuminance(color) * alpha
                top.weight += alpha
            }
        }
        guard let dominant = ArtworkColorMath.dominantColor(in: pixels) else { return nil }
        let palette = ArtworkColorMath.palette(for: dominant)
        let text = ArtworkColorMath.RGB.nearBlack
        return ArtworkPalette(
            background: Color(
                .sRGB, red: palette.background.red, green: palette.background.green, blue: palette.background.blue),
            primaryText: palette.isDark ? .white : Color(.sRGB, red: text.red, green: text.green, blue: text.blue),
            secondaryText: palette.isDark ? .white.opacity(0.7) : .black.opacity(0.6),
            isDark: palette.isDark,
            // Below this white text has the better contrast, above it black.
            isTopDark: top.weight > 0 ? top.light / top.weight < 0.18 : palette.isDark
        )
    }
}
