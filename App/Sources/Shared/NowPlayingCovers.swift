import CoreGraphics
import DesignSystem
import Foundation
import PlaybackEngine

/// The lock screen's, CarPlay's and Bluetooth car stereos' covers, from the app's shared cover cache: the next
/// songs' covers are already on the phone there, so a song change needs no download.
@MainActor
final class NowPlayingCovers: NowPlayingArtworkSource {
    private static let pixelSize = 1_024

    func image(for url: URL) async -> CGImage? {
        try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: Self.pixelSize)
    }

    func cachedImage(for url: URL) -> CGImage? {
        ArtworkPipeline.shared.cachedDecodedImage(for: url, pixelSize: Self.pixelSize)
    }

    func prepare(_ url: URL) {
        ArtworkPipeline.shared.warm(url, pixelSize: Self.pixelSize)
    }
}
