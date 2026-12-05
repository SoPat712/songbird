import CoreGraphics
import Foundation

extension ArtworkPipeline {
    /// Loads a downsampled image through the shared, authenticated artwork cache.
    /// The longest side is rounded up to a supported cache size, capped at 1,200 pixels.
    public func decodedImage(for url: URL, pixelSize: Int = 128) async throws -> CGImage {
        try await image(for: url, pixelSize: max(1, pixelSize)).image
    }

    /// Identifies changes to the credentials used for a decoded-image request, and to the cover itself: a newer
    /// version on the server is loaded by asking again with the same address (`CoverVersions`).
    public func decodedImageRevision(for url: URL?) -> UInt64 {
        requestRevision(for: url) &+ coverRevision &* 0x1_0000_0000
    }
}
