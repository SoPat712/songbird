import CoreGraphics
import SongbirdModels
import SwiftUI

/// A ground for light and for dark mode, ready to be drawn.
public struct ArtworkGroundPicture: Sendable {
    /// Both are made at once: a page that turns dark while it is open turns in the same frame.
    let light: ArtworkGroundImages
    let dark: ArtworkGroundImages
}

struct ArtworkGroundImages: Sendable {
    let ground: CGImage
    /// Its first row, to go on above it where a page is pulled down.
    let top: CGImage
    /// Its first column, to go on beside it while a tablet's page is still moving to the edge of the window.
    let leading: CGImage

    init?(cover: [ArtworkColorMath.RGB], side: Int, shape: ArtworkGroundShape, isDark: Bool) {
        let (width, height) = shape.pixels
        let bytes = ArtworkGroundMath.bitmap(of: cover, side: side, shape: shape, isDark: isDark)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(bytes) as CFData),
            let ground = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
            let top = ground.cropping(to: CGRect(x: 0, y: 0, width: width, height: 1)),
            let leading = ground.cropping(to: CGRect(x: 0, y: 0, width: 1, height: height))
        else { return nil }
        self.ground = ground
        self.top = top
        self.leading = leading
    }
}

/// The pictures behind pages' headers, each made once for a cover, away from the main thread. A blur drawn live over
/// that much of the screen was made again for every frame in which the page scrolled.
@MainActor
public final class ArtworkGrounds {
    public static let shared = ArtworkGrounds()

    /// The covers a page shows: one, or four drawn as one picture; none for a page without a cover.
    struct Key: Hashable, Sendable {
        let covers: [URL]
        let shape: ArtworkGroundShape
    }

    private var pictures: [Key: ArtworkGroundPicture] = [:]
    private var pending: [Key: Task<ArtworkGroundPicture?, Never>] = [:]
    /// Oldest first.
    private var order: [Key] = []
    /// Half a megabyte each: the pages one goes back through.
    private static let limit = 12
    /// The cover is looked at this small. More would only be blurred away again.
    nonisolated static let side = 48

    /// The key of these covers at the addresses they have now.
    func key(for urls: [URL], item: String? = nil, shape: ArtworkGroundShape) -> Key {
        let covers = MixPresentation.mosaicCovers(urls)
        let pipeline = ArtworkPipeline.shared
        return Key(
            covers: covers.compactMap { pipeline.currentCover($0, item: covers.count == 1 ? item : nil) }, shape: shape)
    }

    func known(_ key: Key) -> ArtworkGroundPicture? { pictures[key] }

    /// The ground of these covers; the neutral one where there is no cover or none can be loaded.
    func picture(for key: Key) async -> ArtworkGroundPicture? {
        if let known = pictures[key] { return known }
        // The header and the bar above it ask for the same one.
        if let task = pending[key] { return await task.value }
        let task = Task { await make(key) }
        pending[key] = task
        defer { pending[key] = nil }
        return await task.value
    }

    private func make(_ key: Key) async -> ArtworkGroundPicture? {
        var covers: [ArtworkDecodedImage?] = []
        for url in key.covers {
            // A cover of any size will do, and the one on the tile that opened the page is there already.
            let known = ArtworkPipeline.shared.decodedImage(of: url, near: 256)
            covers.append(
                known == nil ? try? await ArtworkPipeline.shared.image(for: url, pixelSize: 600) : known)
        }
        let isComplete = covers.allSatisfy { $0 != nil }
        guard let picture = await Self.draw(covers.compactMap { $0 }, shape: key.shape) else { return nil }
        // One without a cover that couldn't be reached is only for now.
        if isComplete {
            if pictures.updateValue(picture, forKey: key) == nil { order.append(key) }
            while order.count > Self.limit { pictures[order.removeFirst()] = nil }
        }
        return picture
    }

    @concurrent
    nonisolated private static func draw(
        _ covers: [ArtworkDecodedImage], shape: ArtworkGroundShape
    ) async -> ArtworkGroundPicture? {
        let grey = ArtworkColorMath.RGB(red: 0.32, green: 0.32, blue: 0.34)
        let colors =
            covers.isEmpty
            ? Array(repeating: grey, count: side * side) : colors(of: covers.map(\.image))
        guard let colors,
            let light = ArtworkGroundImages(cover: colors, side: side, shape: shape, isDark: false),
            let dark = ArtworkGroundImages(cover: colors, side: side, shape: shape, isDark: true)
        else { return nil }
        return ArtworkGroundPicture(light: light, dark: dark)
    }

    /// The colors of one cover, or of four drawn two above two.
    nonisolated static func colors(of covers: [CGImage]) -> [ArtworkColorMath.RGB]? {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            // Behind a picture with clear parts, as behind its cover on the page.
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let half = CGFloat(side) / 2
            let places =
                covers.count == 4
                ? [
                    CGRect(x: 0, y: half, width: half, height: half),
                    CGRect(x: half, y: half, width: half, height: half),
                    CGRect(x: 0, y: 0, width: half, height: half), CGRect(x: half, y: 0, width: half, height: half),
                ] : [CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side))]
            for (cover, place) in zip(covers, places) {
                context.saveGState()
                context.clip(to: place)
                // Cropped as the cover itself is.
                let scale = max(place.width / CGFloat(cover.width), place.height / CGFloat(cover.height))
                let size = CGSize(width: CGFloat(cover.width) * scale, height: CGFloat(cover.height) * scale)
                context.draw(
                    cover,
                    in: CGRect(
                        x: place.midX - size.width / 2, y: place.midY - size.height / 2, width: size.width,
                        height: size.height))
                context.restoreGState()
            }
            return true
        }
        guard drawn else { return nil }
        return stride(from: 0, to: bytes.count, by: 4).map { offset in
            ArtworkColorMath.RGB(
                red: Double(bytes[offset]) / 255, green: Double(bytes[offset + 1]) / 255,
                blue: Double(bytes[offset + 2]) / 255)
        }
    }
}

#if canImport(UIKit)
import UIKit

/// The ground behind a page's header, from the top of the screen down: the cover's colors, softly flowing into the page.
/// It moves with the page, and costs no more than a picture does.
///
/// Placed as the background of the header. The view itself draws nothing: it puts the pictures into the scroll view
/// that holds it, behind everything there. A list ends each of its rows at the row's own edges, and the ground has to
/// go on under the bars above the header and under the first songs below it.
public struct ArtworkGround: View {
    let covers: [URL]?
    let item: String?
    let openedFrom: URL?
    let shape: ArtworkGroundShape
    let tail: CGFloat
    let reachesEdge: Bool

    /// - Parameters:
    ///   - covers: The page's cover, or its four; empty for a page without one, nil while that isn't known.
    ///   - item: The server's item the single cover belongs to, for the newest version of it.
    ///   - openedFrom: The cover as the tile had it that opened the page.
    ///   - tail: How far the ground goes on under what follows the header; infinite to the foot of the page.
    ///   - reachesEdge: Nothing stands between the page and the window's leading edge. A sidebar that leaves is gone
    ///     before the page has taken its place, and there was nothing behind it.
    public init(
        covers: [URL]?, item: String? = nil, openedFrom: URL? = nil, shape: ArtworkGroundShape, tail: CGFloat,
        reachesEdge: Bool = false
    ) {
        self.covers = covers
        self.item = item
        self.openedFrom = openedFrom
        self.shape = shape
        self.tail = tail
        self.reachesEdge = reachesEdge
    }

    public var body: some View {
        ArtworkGroundLoading(covers: covers, item: item, openedFrom: openedFrom, shape: shape) { picture in
            ArtworkGroundPlace(
                picture: picture, tail: tail, past: shape == .column ? ArtworkGroundShape.pastColumn : 0,
                reachesEdge: reachesEdge)
        }
    }
}

/// The one ground of a page whose header stands now in one scroll view and now in another, as when a tablet is turned.
///
/// A list keeps a row it has taken out for the next one, and the ground of that row's header stayed behind the songs,
/// beside the new one. With a single ground for both headers, the one that is shown takes it from the other.
@MainActor
public final class ArtworkGroundSlot {
    fileprivate lazy var pictures = ArtworkGroundPictures()

    public init() {}
}

extension EnvironmentValues {
    /// Set by a page that can show its header in two places.
    @Entry public var artworkGroundSlot: ArtworkGroundSlot?
}

/// The same colors, low and still behind a page's top bar, for when the page's own ground has scrolled away.
public struct ArtworkBarGround: View {
    /// From the top of the screen to where its colors have gone.
    public static let height: CGFloat = 190

    let covers: [URL]?
    let item: String?
    let openedFrom: URL?
    @Environment(\.colorScheme) private var colorScheme

    public init(covers: [URL]?, item: String? = nil, openedFrom: URL? = nil) {
        self.covers = covers
        self.item = item
        self.openedFrom = openedFrom
    }

    public var body: some View {
        ArtworkGroundLoading(covers: covers, item: item, openedFrom: openedFrom, shape: .upright) { picture in
            if let picture {
                Image(decorative: (colorScheme == .dark ? picture.dark : picture.light).ground, scale: 1)
                    .resizable()
            } else {
                Color.clear
            }
        }
    }
}

/// Hands on the ground of a page's covers: at once where it was made before, else as soon as it is made.
private struct ArtworkGroundLoading<Content: View>: View {
    let covers: [URL]?
    let item: String?
    let openedFrom: URL?
    let shape: ArtworkGroundShape
    @ViewBuilder let content: (ArtworkGroundPicture?) -> Content
    @State private var loaded: Loaded?

    private struct Loaded {
        let key: ArtworkGrounds.Key
        let picture: ArtworkGroundPicture
    }

    var body: some View {
        let grounds = ArtworkGrounds.shared
        let key = covers.map { grounds.key(for: $0, item: item, shape: shape) }
        let known =
            key.flatMap(grounds.known) ?? openedFrom.flatMap { grounds.known(grounds.key(for: [$0], shape: shape)) }
        // Another cover's stays until this one's is made.
        content(known ?? (loaded?.key.shape == shape ? loaded?.picture : nil))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .task(id: key) {
                guard let key, let picture = await grounds.picture(for: key), !Task.isCancelled else { return }
                loaded = Loaded(key: key, picture: picture)
            }
    }
}

private struct ArtworkGroundPlace: UIViewRepresentable {
    let picture: ArtworkGroundPicture?
    let tail: CGFloat
    let past: CGFloat
    let reachesEdge: Bool

    func makeUIView(context: Context) -> ArtworkGroundAnchor {
        ArtworkGroundAnchor(pictures: context.environment.artworkGroundSlot?.pictures ?? ArtworkGroundPictures())
    }

    func updateUIView(_ anchor: ArtworkGroundAnchor, context: Context) {
        anchor.tail = tail
        anchor.past = past
        anchor.reachesEdge = reachesEdge
        anchor.picture = picture
    }

    static func dismantleUIView(_ anchor: ArtworkGroundAnchor, coordinator: ()) {
        anchor.leave()
    }
}

/// Stands where the header is, and keeps the pictures behind it in the scroll view.
private final class ArtworkGroundAnchor: UIView {
    private let pictures: ArtworkGroundPictures
    var picture: ArtworkGroundPicture? {
        didSet { if holdsPictures { pictures.show(picture) } }
    }
    var tail: CGFloat = 0 {
        didSet { if tail != oldValue { setNeedsLayout() } }
    }
    /// How far the colors reach over the header's right edge.
    var past: CGFloat = 0 {
        didSet { if past != oldValue { setNeedsLayout() } }
    }

    var reachesEdge = false {
        didSet { if holdsPictures { pictures.reachesEdge = reachesEdge } }
    }

    private var holdsPictures: Bool { pictures.anchor === self }

    init(pictures: ArtworkGroundPictures) {
        self.pictures = pictures
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // They stay while a list takes the header's row away; `leave` removes them.
        guard window != nil else { return }
        place()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A header the page no longer shows doesn't take them back.
        if holdsPictures || pictures.anchor?.window == nil { place() }
    }

    /// The header is gone for good. Another one may have the pictures by then.
    func leave() {
        guard holdsPictures else { return }
        pictures.anchor = nil
        pictures.removeFromSuperview()
    }

    private func place() {
        guard
            let scroll = sequence(first: superview, next: { $0?.superview }).lazy
                .compactMap({ $0 as? UIScrollView }).first, bounds.height > 0
        else { return }
        if !holdsPictures {
            pictures.anchor = self
            pictures.reachesEdge = reachesEdge
            pictures.show(picture)
        }
        if pictures.superview !== scroll {
            scroll.insertSubview(pictures, at: 0)
            // Rows come and go above and below it in the order of subviews.
            pictures.layer.zPosition = -1_000
        }
        let header = convert(bounds, to: scroll)
        let across = across(header, in: scroll)
        // At rest the header begins under the bars; the ground begins at the top of the screen.
        let top = header.minY - scroll.safeAreaInsets.top
        let end = tail.isFinite ? header.maxY + tail : max(header.maxY, top + scroll.bounds.height)
        pictures.frame = CGRect(
            x: across.lowerBound, y: top, width: across.upperBound - across.lowerBound, height: end - top)
    }

    private func across(_ header: CGRect, in scroll: UIScrollView) -> ClosedRange<CGFloat> {
        // A tablet's page goes on under the sidebar, which would take on every cover's color.
        if traitCollection.userInterfaceIdiom == .pad { return header.minX...header.maxX + past }
        if scroll.clipsToBounds { return 0...scroll.bounds.width }
        // Beside a phone's notch the page's own color would show as a bar on each side.
        let window = scroll.convert(scroll.window?.bounds ?? scroll.bounds, from: nil)
        return min(0, window.minX)...max(scroll.bounds.width, window.maxX)
    }
}

/// The ground and, above it, its first row drawn on for as far as a page can be pulled down. Beside it its first column
/// goes on in the same way where the page reaches the window's edge.
private final class ArtworkGroundPictures: UIView {
    private let ground = UIImageView()
    private let above = UIImageView()
    private let beside = UIImageView()
    private var picture: ArtworkGroundPicture?
    /// The header they stand behind.
    weak var anchor: ArtworkGroundAnchor?
    var reachesEdge = false {
        didSet {
            guard reachesEdge != oldValue else { return }
            if !reachesEdge, window != nil {
                // Behind a sidebar that opens it goes gently: the sidebar's glass takes on its color.
                UIView.animate(withDuration: 0.3) { self.beside.alpha = 0 }
            } else {
                // There at once: this is set while the system animates the sidebar, and came in with it.
                beside.layer.removeAnimation(forKey: "opacity")
                UIView.performWithoutAnimation { beside.alpha = reachesEdge ? 1 : 0 }
            }
        }
    }
    private static let reach: CGFloat = 1_200

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for view in [ground, above, beside] {
            view.contentMode = .scaleToFill
            addSubview(view)
        }
        beside.alpha = 0
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.draw() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ picture: ArtworkGroundPicture?) {
        guard let picture, picture.dark.ground !== self.picture?.dark.ground else { return }
        let isFirst = self.picture == nil
        self.picture = picture
        draw()
        // A ground that was there when the page opened is simply there. One made since comes in once.
        guard window != nil else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = isFirst ? 0.25 : 0.35
        for view in [ground, above, beside] { view.layer.add(fade, forKey: "ground") }
    }

    private func draw() {
        guard let picture else { return }
        let images = traitCollection.userInterfaceStyle == .dark ? picture.dark : picture.light
        ground.image = UIImage(cgImage: images.ground)
        above.image = UIImage(cgImage: images.top)
        beside.image = UIImage(cgImage: images.leading)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ground.frame = bounds
        // A point of overlap: no seam where the two meet between pixels.
        above.frame = CGRect(x: 0, y: -Self.reach, width: bounds.width, height: Self.reach + 1)
        // No overlap here: where the ground is half clear, it would show as a line.
        beside.frame = CGRect(x: -Self.reach, y: 0, width: Self.reach, height: bounds.height)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The colors of the mode it is shown in, once that is known.
        if window != nil { draw() }
    }
}
#endif
