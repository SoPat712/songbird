import CarPlay
import DesignSystem
import ServerKit
import SongbirdModels
import UIKit

struct CarPlayMixArtwork {
    let request: MixArtworkRequest
    let connection: JellyfinConnection
}

/// Covers for car list rows, through the app's shared artwork cache at the size CarPlay asks for. Rows just
/// shown load first, a few at a time; downloading and decoding stay off the main actor, which only hands each
/// finished image to its row.
@MainActor
final class CarPlayArtwork {
    private static let concurrentLoads = 3
    private struct Waiter {
        weak var item: CPListItem?
    }
    private enum CoverKey: Hashable {
        case artwork([URL])
        case mix(MixArtworkRequest)
    }
    private struct CoverRequest {
        let urls: [URL]
        let mix: CarPlayMixArtwork?
    }

    private let scale: CGFloat
    private let pixelSize: Int
    private let images = NSCache<NSString, UIImage>()
    private var mixImages: [MixArtworkRequest: UIImage] = [:]
    private var queue: [CoverKey] = []
    private var covers: [CoverKey: CoverRequest] = [:]
    private var waiters: [CoverKey: [Waiter]] = [:]
    /// Covers that didn't load, with the rows still showing a placeholder for them.
    private var failed: [CoverKey: (request: CoverRequest, waiters: [Waiter])] = [:]
    private var running = 0
    private var isStopped = false
    /// Shown until a cover arrives, and for songs without one, so rows don't shift when covers load.
    private(set) lazy var placeholder = makePlaceholder()

    init(scale: CGFloat) {
        self.scale = scale
        let size = CPListItem.maximumImageSize
        pixelSize = max(1, Int((max(size.width, size.height) * scale).rounded(.up)))
        images.countLimit = 400
    }

    func cachedImage(for urls: [URL]) -> UIImage? {
        guard !urls.isEmpty else { return nil }
        return images.object(forKey: Self.key(urls) as NSString)
    }

    func cachedImage(for request: MixArtworkRequest) -> UIImage? {
        mixImages[request]
    }

    /// Queues the rows' covers ahead of older lists' covers; rows sharing a cover share one load.
    func load(_ rows: [CarPlayRow]) {
        guard !isStopped else { return }
        var batch: [CoverKey] = []
        for row in rows where !row.artwork.isEmpty || row.mixArtwork != nil {
            let key =
                row.mixArtwork.map { CoverKey.mix($0.request) }
                ?? .artwork(MixPresentation.mosaicCovers(row.artwork))
            let cached =
                row.mixArtwork.flatMap { cachedImage(for: $0.request) }
                ?? cachedImage(for: row.artwork)
            if let image = cached {
                row.item.setImage(image)
                continue
            }
            if waiters[key] == nil {
                waiters[key] = []
                covers[key] = CoverRequest(urls: row.artwork, mix: row.mixArtwork)
                batch.append(key)
            } else if let index = queue.firstIndex(of: key) {
                queue.remove(at: index)
                batch.append(key)
            }
            waiters[key, default: []].append(Waiter(item: row.item))
        }
        queue.insert(contentsOf: batch, at: 0)
        pump()
    }

    /// Asks again for the covers that didn't load. A tab's rows aren't built again while its content is the same, so
    /// after a patch without coverage they stayed grey for the rest of the drive.
    func retryFailed() {
        guard !isStopped, !failed.isEmpty else { return }
        let retried = failed.filter { waiters[$0.key] == nil }
        failed = [:]
        for (key, cover) in retried {
            waiters[key] = cover.waiters
            covers[key] = cover.request
            queue.append(key)
        }
        pump()
    }

    func stop() {
        isStopped = true
        failed = [:]
        queue = []
        covers = [:]
        waiters = [:]
        mixImages = [:]
    }

    private func pump() {
        while running < Self.concurrentLoads, !isStopped, !queue.isEmpty {
            let key = queue.removeFirst()
            // Rows that left the screen (their list was popped) no longer need their cover.
            waiters[key]?.removeAll { $0.item == nil }
            guard waiters[key]?.isEmpty == false, let request = covers[key] else {
                waiters[key] = nil
                covers[key] = nil
                continue
            }
            running += 1
            let pixelSize = pixelSize
            Task { [weak self] in
                var urls = request.urls
                if let mix = request.mix {
                    urls = await MixArtworkCache.shared.covers(
                        for: mix.request, connection: mix.connection, capabilities: mix.request.source.capabilities
                    )
                }
                let image = await Self.image(for: urls, pixelSize: pixelSize)
                self?.finish(key, image: image)
            }
        }
    }

    private func finish(_ key: CoverKey, image: CGImage?) {
        running -= 1
        if let image, !isStopped {
            let picture = UIImage(cgImage: image, scale: scale, orientation: .up)
            switch key {
            case .artwork(let urls):
                images.setObject(picture, forKey: Self.key(urls) as NSString)
            case .mix(let request):
                if mixImages.count >= 100 { mixImages.removeAll(keepingCapacity: true) }
                mixImages[request] = picture
            }
            for waiter in waiters[key] ?? [] { waiter.item?.setImage(picture) }
        } else if !isStopped, let request = covers[key] {
            let shown = (waiters[key] ?? []).filter { $0.item != nil }
            if failed.count >= 200 { failed = failed.filter { $0.value.waiters.contains { $0.item != nil } } }
            if !shown.isEmpty { failed[key] = (request, shown) }
        }
        waiters[key] = nil
        covers[key] = nil
        pump()
    }

    private static func key(_ urls: [URL]) -> String {
        MixPresentation.mosaicCovers(urls).map(\.absoluteString).joined(separator: "\n")
    }

    /// One cover, or a mix's four in a square like the phone's mosaic.
    private nonisolated static func image(for urls: [URL], pixelSize: Int) async -> CGImage? {
        let covers = MixPresentation.mosaicCovers(urls)
        guard covers.count == 4 else {
            guard let url = covers.first,
                let cover = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: pixelSize)
            else { return nil }
            guard cover.width != cover.height else { return cover }
            // A row is as tall as its picture: a wide cover made its row lower than its neighbours. Its short side
            // has to fill the square, so it is read larger.
            let larger = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: pixelSize * 2)
            return square(pixelSize) { fill($0, with: larger ?? cover, in: $1) }
        }
        let tiles = await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (index, url) in covers.enumerated() {
                group.addTask {
                    (index, try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: pixelSize / 2))
                }
            }
            var tiles = [CGImage?](repeating: nil, count: covers.count)
            for await (index, tile) in group { tiles[index] = tile }
            return tiles
        }
        return mosaic(tiles, pixelSize: pixelSize)
    }

    private nonisolated static func mosaic(_ tiles: [CGImage?], pixelSize: Int) -> CGImage? {
        guard tiles.contains(where: { $0 != nil }) else { return nil }
        return square(pixelSize) { context, _ in
            let half = CGFloat(pixelSize) / 2
            for (index, tile) in tiles.enumerated() {
                guard let tile else { continue }
                // Core Graphics counts up from the bottom, so the first cover lands top left.
                let cell = CGRect(x: CGFloat(index % 2) * half, y: index < 2 ? half : 0, width: half, height: half)
                fill(context, with: tile, in: cell)
            }
        }
    }

    private nonisolated static func square(_ pixelSize: Int, draw: (CGContext, CGRect) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        context.interpolationQuality = .high
        draw(context, CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        return context.makeImage()
    }

    /// Draws a cover over the whole of a square, its long sides cut off alike.
    private nonisolated static func fill(_ context: CGContext, with cover: CGImage, in cell: CGRect) {
        let width = CGFloat(cover.width)
        let height = CGFloat(cover.height)
        let scale = max(cell.width / max(1, width), cell.height / max(1, height))
        context.saveGState()
        context.clip(to: cell)
        context.draw(
            cover,
            in: CGRect(
                x: cell.midX - width * scale / 2, y: cell.midY - height * scale / 2,
                width: width * scale, height: height * scale))
        context.restoreGState()
    }

    /// A row's symbol in the middle of a picture that is as wide as its neighbours': symbols have widths of their own,
    /// and each row's text begins where its picture ends.
    func symbol(_ name: String, besideCovers: Bool) -> UIImage? {
        guard let symbol = UIImage(systemName: name) else { return nil }
        let size = besideCovers ? CPListItem.maximumImageSize : CGSize(width: 26, height: 26)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            symbol.draw(
                at: CGPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2))
        }.withRenderingMode(.alwaysTemplate)
    }

    private func makePlaceholder() -> UIImage {
        let size = CPListItem.maximumImageSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let side = min(size.width, size.height)
            UIColor.systemGray.withAlphaComponent(0.25).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: side * 0.12).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: side * 0.36, weight: .medium)
            if let note = UIImage(systemName: "music.note", withConfiguration: configuration)?
                .withTintColor(.systemGray, renderingMode: .alwaysOriginal)
            {
                note.draw(at: CGPoint(x: (size.width - note.size.width) / 2, y: (size.height - note.size.height) / 2))
            }
        }
    }
}
