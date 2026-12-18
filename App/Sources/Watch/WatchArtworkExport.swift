import CoreGraphics
import DesignSystem
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Small JPEG covers for the Watch, made from the app's shared artwork cache so a cover the phone has shown
/// costs no download.
enum WatchArtworkExport {
    /// A JPEG at most about `pixels` on its longer side, or nil when the cover can't load. Downloading and
    /// decoding happen in the artwork pipeline's own tasks, and encoding off the main actor.
    @MainActor
    static func jpeg(for url: URL, pixels: Int) async -> Data? {
        guard let image = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: pixels) else {
            return nil
        }
        return await Task.detached(priority: .userInitiated) { encode(image, pixels: pixels) }.value
    }

    private static func encode(_ image: CGImage, pixels: Int) -> Data? {
        // The pipeline rounds sizes up to its cache buckets; a cover larger than asked is drawn down first.
        let scale = min(1, Double(pixels) / Double(max(image.width, image.height)))
        var output = image
        if scale < 1,
            let context = CGContext(
                data: nil, width: max(1, Int((Double(image.width) * scale).rounded())),
                height: max(1, Int((Double(image.height) * scale).rounded())), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            output = context.makeImage() ?? image
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            return nil
        }
        CGImageDestinationAddImage(
            destination, output, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
