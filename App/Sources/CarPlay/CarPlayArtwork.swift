import CarPlay
import DesignSystem
import ServerKit
import SongbirdModels
import UIKit

struct CarPlayMixArtwork {
    let request: MixArtworkRequest
    let connection: JellyfinConnection
}

/// What a picture in the car is made of: a cover, a mix's four, or the covers a mix's songs are still asked for.
struct CarPlayCover {
    var urls: [URL] = []
    var mix: CarPlayMixArtwork?
    /// The library item it belongs to, where the page that loaded it had no address for its cover: it shows once the
    /// server names one (`CoverVersions`), as on the phone.
    var item: String?
}

/// Where a picture stands in the car, which says how large it is.
enum CarPlayPictureSize: Hashable {
    /// Beside a row's title.
    case row
    /// On a small tile, beside its title.
    case tile
    /// Above its title, in a row of covers.
    case cover
    /// At the top of an album's or playlist's page.
    case page

    @MainActor var points: CGSize {
        switch self {
        case .row: return CPListItem.maximumImageSize
        case .tile: return CPListImageRowItemCondensedElement.maximumImageSize
        case .cover: return CPListImageRowItemRowElement.maximumImageSize
        case .page:
            if #available(iOS 27.0, *) {
                let size = CPThumbnailImage.maximumImageSize(forAspectRatio: 1)
                if size.width > 0, size.height > 0 { return size }
            }
            return CGSize(width: 200, height: 200)
        }
    }
}

/// Something in the car that shows a picture and gets its cover when that has loaded.
@MainActor
protocol CarPlayPictured: AnyObject {
    var pictureSize: CarPlayPictureSize { get }
    /// The cover still to come; nil when the picture shown is the right one.
    var cover: CarPlayCover? { get }
    func show(_ picture: UIImage)
}

/// Covers for the car's lists, through the app's shared artwork cache at the size CarPlay asks for. Lists just
/// shown load first, a few at a time; downloading and decoding stay off the main actor, which only hands each
/// finished image to its place.
@MainActor
final class CarPlayArtwork {
    private static let concurrentLoads = 3
    private struct Waiter {
        weak var place: (any CarPlayPictured)?
    }
    private struct CoverKey: Hashable {
        enum Picture: Hashable {
            case artwork([URL])
            case mix(MixArtworkRequest)
            case item(String)
        }
        let picture: Picture
        let size: CarPlayPictureSize

        init?(_ cover: CarPlayCover, size: CarPlayPictureSize) {
            if let mix = cover.mix {
                picture = .mix(mix.request)
            } else if !cover.urls.isEmpty {
                picture = .artwork(MixPresentation.mosaicCovers(cover.urls))
            } else if let item = cover.item {
                picture = .item(item)
            } else {
                return nil
            }
            self.size = size
        }
    }
    private final class ImageKey: NSObject {
        let key: CoverKey
        init(_ key: CoverKey) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? ImageKey)?.key == key }
    }

    private let scale: CGFloat
    private let images = NSCache<ImageKey, UIImage>()
    private var mixImages: [CoverKey: UIImage] = [:]
    private var queue: [CoverKey] = []
    private var covers: [CoverKey: CarPlayCover] = [:]
    private var waiters: [CoverKey: [Waiter]] = [:]
    /// Covers that didn't load, with the places still showing a placeholder for them.
    private var failed: [CoverKey: (cover: CarPlayCover, waiters: [Waiter])] = [:]
    private var running = 0
    private var isStopped = false
    private var coverChanges: (any NSObjectProtocol)?
    private var placeholders: [CarPlayPictureSize: UIImage] = [:]
    /// Beside a past search, which has no cover, so its words begin where the names around it do.
    private(set) lazy var searchTile = makeTile("magnifyingglass", size: .row)

    init(scale: CGFloat) {
        self.scale = scale
        images.countLimit = 400
        images.totalCostLimit = 60_000_000
        coverChanges = NotificationCenter.default.addObserver(
            forName: CoverVersions.didChange, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.loadFound() }
        }
    }

    /// Shown until a cover arrives, and for songs without one, so nothing shifts when covers load.
    func placeholder(_ size: CarPlayPictureSize) -> UIImage {
        if let made = placeholders[size] { return made }
        let made = makeTile("music.note", size: size)
        placeholders[size] = made
        return made
    }

    func cachedImage(for cover: CarPlayCover, size: CarPlayPictureSize) -> UIImage? {
        guard let key = CoverKey(cover, size: size) else { return nil }
        return cachedImage(key)
    }

    private func cachedImage(_ key: CoverKey) -> UIImage? {
        if case .mix = key.picture { return mixImages[key] }
        return images.object(forKey: ImageKey(key))
    }

    /// Queues the places' covers ahead of older lists' covers; places sharing a cover share one load.
    func load(_ places: [any CarPlayPictured]) {
        guard !isStopped else { return }
        var batch: [CoverKey] = []
        for place in places {
            guard let cover = place.cover, let key = CoverKey(cover, size: place.pictureSize) else { continue }
            if let image = cachedImage(key) {
                place.show(image)
                continue
            }
            if waiters[key] == nil {
                waiters[key] = []
                covers[key] = cover
                batch.append(key)
            } else if let index = queue.firstIndex(of: key) {
                queue.remove(at: index)
                batch.append(key)
            }
            waiters[key, default: []].append(Waiter(place: place))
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
        load(again: retried)
    }

    /// Loads the covers that had no address, now that the server has named theirs.
    private func loadFound() {
        guard !isStopped else { return }
        let found = failed.filter { key, missing in waiters[key] == nil && !Self.addressesOfItem(missing.cover).isEmpty
        }
        guard !found.isEmpty else { return }
        for key in found.keys { failed[key] = nil }
        load(again: found)
    }

    private func load(again retried: [CoverKey: (cover: CarPlayCover, waiters: [Waiter])]) {
        for (key, missing) in retried {
            waiters[key] = missing.waiters
            covers[key] = missing.cover
            queue.append(key)
        }
        pump()
    }

    private static func addressesOfItem(_ cover: CarPlayCover) -> [URL] {
        guard cover.urls.isEmpty, let item = cover.item else { return [] }
        return [ArtworkPipeline.shared.currentCover(nil, item: item)].compactMap { $0 }
    }

    func stop() {
        isStopped = true
        if let coverChanges { NotificationCenter.default.removeObserver(coverChanges) }
        coverChanges = nil
        failed = [:]
        queue = []
        covers = [:]
        waiters = [:]
        mixImages = [:]
    }

    private func pump() {
        while running < Self.concurrentLoads, !isStopped, !queue.isEmpty {
            let key = queue.removeFirst()
            // Places that left the screen (their list was popped) no longer need their cover.
            waiters[key]?.removeAll { $0.place == nil }
            guard waiters[key]?.isEmpty == false, let cover = covers[key] else {
                waiters[key] = nil
                covers[key] = nil
                continue
            }
            running += 1
            let pixelSize = pixelSize(key.size)
            Task { [weak self] in
                var urls = cover.urls.isEmpty ? Self.addressesOfItem(cover) : cover.urls
                if let mix = cover.mix {
                    urls = await MixArtworkCache.shared.covers(
                        for: mix.request, connection: mix.connection, capabilities: mix.request.source.capabilities
                    )
                }
                // Without a pause when there is no address yet, or one named in between would be missed.
                let image = urls.isEmpty ? nil : await Self.image(for: urls, pixelSize: pixelSize)
                self?.finish(key, image: image)
            }
        }
    }

    private func finish(_ key: CoverKey, image: CGImage?) {
        running -= 1
        if let image, !isStopped {
            let picture = UIImage(cgImage: image, scale: scale, orientation: .up)
            if case .mix = key.picture {
                if mixImages.count >= 60 { mixImages.removeAll(keepingCapacity: true) }
                mixImages[key] = picture
            } else {
                images.setObject(picture, forKey: ImageKey(key), cost: image.bytesPerRow * image.height)
            }
            for waiter in waiters[key] ?? [] { waiter.place?.show(picture) }
        } else if !isStopped, let cover = covers[key] {
            let shown = (waiters[key] ?? []).filter { $0.place != nil }
            if failed.count >= 200 { failed = failed.filter { $0.value.waiters.contains { $0.place != nil } } }
            if !shown.isEmpty { failed[key] = (cover, shown) }
        }
        waiters[key] = nil
        covers[key] = nil
        pump()
    }

    private func pixelSize(_ size: CarPlayPictureSize) -> Int {
        let points = size.points
        return max(1, Int((max(points.width, points.height) * scale).rounded(.up)))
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

    /// A symbol on a tile as large as a cover, for a row among covers. In a grey of its own: CarPlay recolours only the
    /// system's symbols for the dark look and the highlighted row, and a drawn black one disappeared there.
    private func makeTile(_ symbol: String, size: CarPlayPictureSize) -> UIImage {
        // Only a row's picture is shown as it comes; the others are given round corners by the car.
        draw(symbol, on: .systemGray.withAlphaComponent(0.25), in: .systemGray, size: size, roundsCorners: size == .row)
    }

    /// A white symbol on a color of its own, which reads the same in the car's light and dark looks.
    func categoryTile(_ symbol: String, color: UIColor, size: CarPlayPictureSize) -> UIImage {
        draw(symbol, on: color, in: .white, size: size, roundsCorners: size == .row)
    }

    private func draw(
        _ symbol: String, on background: UIColor, in color: UIColor, size: CarPlayPictureSize, roundsCorners: Bool
    ) -> UIImage {
        let size = size.points
        return renderer(size).image { _ in
            let side = min(size.width, size.height)
            background.setFill()
            UIBezierPath(
                roundedRect: CGRect(origin: .zero, size: size), cornerRadius: roundsCorners ? side * 0.12 : 0
            ).fill()
            Self.draw(symbol, height: side * 0.36, in: color, at: CGPoint(x: size.width / 2, y: size.height / 2))
        }
    }

    /// A cover with the playing mark on its corner: a cover in a row of several has no mark of the car's own.
    func playing(_ cover: UIImage) -> UIImage {
        let size = cover.size
        let side = min(size.width, size.height) * 0.3
        return renderer(size).image { _ in
            cover.draw(in: CGRect(origin: .zero, size: size))
            let disc = CGRect(
                x: size.width - side * 1.25, y: size.height - side * 1.25, width: side, height: side)
            UIColor.black.withAlphaComponent(0.65).setFill()
            UIBezierPath(ovalIn: disc).fill()
            Self.draw("waveform", height: side * 0.5, in: .white, at: CGPoint(x: disc.midX, y: disc.midY))
        }
    }

    private func renderer(_ size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    private static func draw(_ symbol: String, height: CGFloat, in color: UIColor, at center: CGPoint) {
        let configuration = UIImage.SymbolConfiguration(pointSize: height, weight: .medium)
        guard
            let drawn = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(color, renderingMode: .alwaysOriginal)
        else { return }
        drawn.draw(at: CGPoint(x: center.x - drawn.size.width / 2, y: center.y - drawn.size.height / 2))
    }
}
