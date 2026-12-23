import CoreImage
import SwiftUI

/// The lower part of a cover, softened and going over into the page's color, for controls that lie on it. It has no
/// edge of its own.
///
/// The picture is made once for a cover and a color. Blurred and masked live, it was blurred and masked again for
/// every frame in which the cover moved.
public struct ArtworkFade: View {
    let url: URL?
    let item: String?
    let color: Color

    @State private var loaded: (key: ArtworkFadeKey, image: ArtworkDecodedImage)?

    /// Fills its frame, which is the cover's own.
    public init(url: URL?, item: String? = nil, color: Color) {
        self.url = url
        self.item = item
        self.color = color
    }

    public var body: some View {
        let pipeline = ArtworkPipeline.shared
        let source = pipeline.currentCover(url, item: item)
        let key = ArtworkFadeKey(
            url: source, color: color.resolve(in: EnvironmentValues()),
            authorizationRevision: pipeline.requestRevision(for: source))
        // The same cover in the last song's color stays until the new one is ready.
        let image = ArtworkFades.shared.cached(key) ?? (loaded?.key.url == source ? loaded?.image : nil)
        ZStack {
            if let image {
                Image(decorative: image.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
            } else {
                LinearGradient(stops: Self.stops(color), startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: key) {
            guard let image = await ArtworkFades.shared.image(for: key), !Task.isCancelled else { return }
            loaded = (key, image)
        }
    }

    /// Without a cover, or until it has loaded.
    private static func stops(_ color: Color) -> [Gradient.Stop] {
        ArtworkFades.tint.map { Gradient.Stop(color: color.opacity($0.opacity), location: $0.location) }
    }
}

struct ArtworkFadeKey: Hashable, Sendable {
    let url: URL?
    let color: Color.Resolved
    let authorizationRevision: UInt64
}

@MainActor
final class ArtworkFades {
    static let shared = ArtworkFades()

    private var images: [ArtworkFadeKey: ArtworkDecodedImage] = [:]
    /// Oldest first.
    private var order: [ArtworkFadeKey] = []
    private static let limit = 9
    private nonisolated static let side = 256

    /// The page's color over the softened cover, from the top of the picture down.
    nonisolated static let tint = curve(from: 0.36, to: 0.86, reaching: 0.84)
    /// How much of the softened copy shows.
    private nonisolated static let cover = curve(from: 0.34, to: 0.7, reaching: 1)

    /// Slow at both ends: where a straight gradient begins, a pale cover shows a line.
    private nonisolated static func curve(
        from start: CGFloat, to end: CGFloat, reaching most: CGFloat
    ) -> [(location: CGFloat, opacity: CGFloat)] {
        (0...12).map { step in
            let t = CGFloat(step) / 12
            return (start + (end - start) * t, most * t * t * t * (t * (6 * t - 15) + 10))
        }
    }

    func cached(_ key: ArtworkFadeKey) -> ArtworkDecodedImage? { images[key] }

    func image(for key: ArtworkFadeKey) async -> ArtworkDecodedImage? {
        if let image = images[key] { return image }
        guard let url = key.url,
            let cover = try? await ArtworkPipeline.shared.image(for: url, pixelSize: Self.side),
            let image = await Self.picture(of: cover, color: key.color)
        else { return nil }
        if images.updateValue(image, forKey: key) == nil { order.append(key) }
        while order.count > Self.limit { images[order.removeFirst()] = nil }
        return image
    }

    @concurrent
    nonisolated static func picture(
        of cover: ArtworkDecodedImage, color: Color.Resolved
    ) async -> ArtworkDecodedImage? {
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        // Cropped as the cover itself is.
        let width = CGFloat(cover.image.width)
        let height = CGFloat(cover.image.height)
        let scale = max(bounds.width / width, bounds.height / height)
        context.draw(
            cover.image,
            in: CGRect(
                x: (bounds.width - width * scale) / 2, y: (bounds.height - height * scale) / 2, width: width * scale,
                height: height * scale))
        guard let sharp = context.makeImage() else { return nil }
        let soft = CIImage(cgImage: sharp).clampedToExtent()
            .applyingGaussianBlur(sigma: Double(side) * 0.053)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15])
        guard let blurred = CIContext(options: [.cacheIntermediates: false]).createCGImage(soft, from: bounds) else {
            return nil
        }
        context.clear(bounds)
        context.draw(blurred, in: bounds)
        let tintColor = color.cgColor
        guard let tint = gradient(tint, of: tintColor, in: space),
            let mask = gradient(Self.cover, of: CGColor(gray: 0, alpha: 1), in: space)
        else { return nil }
        // A bitmap's first row is its highest one.
        let top = CGPoint(x: 0, y: bounds.maxY)
        let ends: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        context.drawLinearGradient(tint, start: top, end: .zero, options: ends)
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(mask, start: top, end: .zero, options: ends)
        return context.makeImage().map(ArtworkDecodedImage.init)
    }

    private nonisolated static func gradient(
        _ stops: [(location: CGFloat, opacity: CGFloat)], of color: CGColor, in space: CGColorSpace
    ) -> CGGradient? {
        CGGradient(
            colorsSpace: space, colors: stops.compactMap { color.copy(alpha: $0.opacity) } as CFArray,
            locations: stops.map(\.location))
    }
}
