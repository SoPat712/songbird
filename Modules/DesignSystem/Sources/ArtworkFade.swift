import CoreImage
import SwiftUI

/// A cover whose lower part softens and dissolves, so the page itself shows behind controls that lie there. Any one
/// color in its place looks like a box as soon as the page has another.
///
/// The dissolving picture is made once for a cover and takes the cover's place. Blurred and masked live, the cover was
/// blurred and masked again for every frame in which it moved.
public struct ArtworkFade<Cover: View>: View {
    let url: URL?
    let item: String?
    let cornerRadius: CGFloat
    let amount: Double
    let cover: Cover

    @State private var loaded: (key: ArtworkFadeKey, image: ArtworkDecodedImage)?

    /// - Parameter amount: 0 shows the whole cover, 1 the dissolving one.
    public init(
        url: URL?, item: String? = nil, cornerRadius: CGFloat, amount: Double, @ViewBuilder cover: () -> Cover
    ) {
        self.url = url
        self.item = item
        self.cornerRadius = cornerRadius
        self.amount = amount
        self.cover = cover()
    }

    public var body: some View {
        let pipeline = ArtworkPipeline.shared
        let source = pipeline.currentCover(url, item: item)
        let key = ArtworkFadeKey(url: source, authorizationRevision: pipeline.requestRevision(for: source))
        let image = ArtworkFades.shared.cached(key) ?? (loaded?.key.url == source ? loaded?.image : nil)
        ZStack {
            if let image {
                Image(decorative: image.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                    .opacity(amount > 0 ? 1 : 0)
                    // Under the cover, which then fades off it: fading both at once would let the page through.
                    .transition(.identity)
            }
            if source == nil, amount > 0 {
                cover.mask {
                    LinearGradient(stops: Self.stops(amount), startPoint: .top, endPoint: .bottom)
                }
            } else {
                cover
                    .opacity(image == nil ? 1 : 1 - amount)
                    .animation(.easeOut(duration: 0.2), value: image == nil)
            }
        }
        .accessibilityHidden(true)
        .task(id: amount > 0 ? key : nil) {
            guard amount > 0, let image = await ArtworkFades.shared.image(for: key), !Task.isCancelled else { return }
            loaded = (key, image)
        }
    }

    /// For the mark that stands in for a missing cover.
    private static func stops(_ amount: Double) -> [Gradient.Stop] {
        ArtworkFades.gone.map { Gradient.Stop(color: .black.opacity(1 - $0.opacity * amount), location: $0.location) }
    }
}

struct ArtworkFadeKey: Hashable, Sendable {
    let url: URL?
    let authorizationRevision: UInt64
}

@MainActor
final class ArtworkFades {
    static let shared = ArtworkFades()

    private var images: [ArtworkFadeKey: ArtworkDecodedImage] = [:]
    /// Oldest first.
    private var order: [ArtworkFadeKey] = []
    /// The song's, its neighbours' and the one it follows; they are as large as the cover itself.
    private static let limit = 4
    private nonisolated static let side = 1_080
    /// The softened copy needs no detail.
    private nonisolated static let softSide = 256

    /// How much of the cover has dissolved, from the top of the picture down.
    nonisolated static let gone = curve(from: 0.4, to: 0.84)
    /// How much of the softened copy shows.
    private nonisolated static let soft = curve(from: 0.34, to: 0.66)

    /// Slow at both ends: where a straight gradient begins, a pale cover shows a line.
    private nonisolated static func curve(
        from start: CGFloat, to end: CGFloat
    ) -> [(location: CGFloat, opacity: CGFloat)] {
        (0...12).map { step in
            let t = CGFloat(step) / 12
            return (start + (end - start) * t, t * t * t * (t * (6 * t - 15) + 10))
        }
    }

    func cached(_ key: ArtworkFadeKey) -> ArtworkDecodedImage? { images[key] }

    func image(for key: ArtworkFadeKey) async -> ArtworkDecodedImage? {
        if let image = images[key] { return image }
        guard let url = key.url,
            let cover = try? await ArtworkPipeline.shared.image(for: url, pixelSize: Self.side),
            let image = await Self.picture(of: cover)
        else { return nil }
        if images.updateValue(image, forKey: key) == nil { order.append(key) }
        while order.count > Self.limit { images[order.removeFirst()] = nil }
        return image
    }

    @concurrent
    nonisolated static func picture(of cover: ArtworkDecodedImage) async -> ArtworkDecodedImage? {
        guard let small = context(side: softSide), let softened = context(side: side),
            let picture = context(side: side)
        else { return nil }
        draw(cover.image, filling: small)
        guard let sharp = small.makeImage() else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: softSide, height: softSide)
        let blur = CIImage(cgImage: sharp).clampedToExtent()
            .applyingGaussianBlur(sigma: Double(softSide) * 0.053)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15])
        guard let blurred = CIContext(options: [.cacheIntermediates: false]).createCGImage(blur, from: bounds) else {
            return nil
        }
        draw(blurred, filling: softened)
        keep(soft, of: softened)
        guard let over = softened.makeImage() else { return nil }
        draw(cover.image, filling: picture)
        draw(over, filling: picture)
        keep(gone.map { ($0.location, 1 - $0.opacity) }, of: picture)
        return picture.makeImage().map(ArtworkDecodedImage.init)
    }

    private nonisolated static func context(side: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .high
        return context
    }

    /// Cropped as the cover itself is.
    private nonisolated static func draw(_ image: CGImage, filling context: CGContext) {
        let side = CGFloat(context.width)
        let scale = max(side / CGFloat(image.width), side / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.draw(
            image,
            in: CGRect(
                x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
    }

    /// Leaves this much of what is drawn, from the top down.
    private nonisolated static func keep(
        _ stops: [(location: CGFloat, opacity: CGFloat)], of context: CGContext
    ) {
        let colors = stops.map { CGColor(gray: 0, alpha: $0.opacity) } as CFArray
        guard let space = context.colorSpace,
            let gradient = CGGradient(colorsSpace: space, colors: colors, locations: stops.map(\.location))
        else { return }
        context.setBlendMode(.destinationIn)
        // A bitmap's first row is its highest one.
        context.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: CGFloat(context.height)), end: .zero,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.setBlendMode(.normal)
    }
}
