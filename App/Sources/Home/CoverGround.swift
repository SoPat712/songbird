import CoreGraphics
import DesignSystem
import SwiftUI

/// A cover's colors run into each other, for words to stand on. The picture is worked out once and kept: a live blur
/// is drawn again with every frame that the row under it scrolls.
enum CoverGround: Hashable, Sendable {
    /// Under the white words of a Play now card.
    case card
    /// Behind the top of Home. Its lower edge is the page's own color.
    case page(isDark: Bool)

    /// In pixels. There is nothing sharp in it, so one pixel to a point is plenty.
    private var size: (width: Int, height: Int) {
        switch self {
        case .card: (150, 92)
        case .page: (402, 330)
        }
    }

    /// The cover is averaged into this many fields, which then run into each other.
    private var fields: (columns: Int, rows: Int) {
        switch self {
        case .card: (5, 3)
        case .page: (4, 3)
        }
    }

    /// A field's color as words can stand on it, from a cover's color with each part from 0 to 1.
    func shade(_ color: SIMD3<Float>) -> SIMD3<Float> {
        switch self {
        case .card:
            let gray = (color * SIMD3(0.299, 0.587, 0.114)).sum()
            let vivid = (SIMD3(repeating: gray) + (color - gray) * 2).clamped(
                lowerBound: .zero, upperBound: .one)
            // Dark colors keep about their brightness, and white ends at 0.4, where white words still stand out 5 to 1.
            var shade = SIMD3<Float>.zero
            for part in 0..<3 { shade[part] = 0.46 * (1 - exp(-2 * vivid[part])) }
            return shade
        case .page(let isDark):
            let wash = CoverWash(red: Double(color.x), green: Double(color.y), blue: Double(color.z), isDark: isDark)
            return SIMD3(Float(wash.red), Float(wash.green), Float(wash.blue))
        }
    }

    /// How much of the colors shows at a height from 0 at the top to 1.
    private func strength(at height: Float) -> Float {
        guard case .page = self else { return 1 }
        let rest = 1 - height
        return rest * rest * (3 - 2 * rest)
    }

    private var pageColor: SIMD3<Float> {
        self == .page(isDark: true) ? SIMD3(11, 11, 13) / 255 : .one
    }

    func picture(of cover: CGImage) -> CGImage? {
        guard let fieldColors = averages(of: cover)?.map(shade) else { return nil }
        let (width, height) = size
        let across = Self.weights(length: width, fields: fields.columns)
        let down = Self.weights(length: height, fields: fields.rows)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var noise = Noise()
        for y in 0..<height {
            let line = (0..<fields.columns).map { column in
                (0..<fields.rows).reduce(SIMD3<Float>.zero) {
                    $0 + fieldColors[$1 * fields.columns + column] * down[y][$1]
                }
            }
            let strength = strength(at: Float(y) / Float(height - 1))
            for x in 0..<width {
                var color = SIMD3<Float>.zero
                for column in 0..<fields.columns { color += line[column] * across[x][column] }
                color = pageColor + (color - pageColor) * strength
                // The steps between 8-bit colors are wide enough here to be seen as bands. A little noise hides them.
                let level = (color * 255 + noise.next()).rounded(.toNearestOrAwayFromZero)
                    .clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 255))
                for part in 0..<3 { pixels[(y * width + x) * 4 + part] = UInt8(level[part]) }
            }
        }
        return Self.image(pixels, width: width, height: height)
    }

    /// The part of the cover that fills the picture, averaged field by field.
    private func averages(of cover: CGImage) -> [SIMD3<Float>]? {
        let side = 60
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: Self.colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(cover, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard isDrawn else { return nil }
        let shown = side * size.height / size.width
        let top = (side - shown) / 2
        return (0..<fields.rows * fields.columns).map { field in
            let rows = Self.span(field / fields.columns, of: fields.rows, in: shown)
            let columns = Self.span(field % fields.columns, of: fields.columns, in: side)
            var sum = SIMD3<Float>.zero
            for y in rows {
                for x in columns {
                    let start = ((top + y) * side + x) * 4
                    sum += SIMD3(Float(pixels[start]), Float(pixels[start + 1]), Float(pixels[start + 2]))
                }
            }
            return sum / (255 * Float(rows.count * columns.count))
        }
    }

    private static func span(_ field: Int, of fields: Int, in length: Int) -> Range<Int> {
        length * field / fields..<length * (field + 1) / fields
    }

    /// How much of each field is in each pixel along one side. They add up to 1.
    private static func weights(length: Int, fields: Int) -> [[Float]] {
        (0..<length).map { position in
            let place = (Float(position) + 0.5) / Float(length) * Float(fields) - 0.5
            let shares = (0..<fields).map { field in
                let distance = (place - Float(field)) / 0.75
                return exp(-distance * distance / 2)
            }
            let sum = shares.reduce(0, +)
            return shares.map { $0 / sum }
        }
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private static func image(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Noise within one 8-bit step up or down, the same for every picture.
    private struct Noise {
        private var state: UInt32 = 2_463_534_242

        private mutating func random() -> Float {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return Float(state >> 8) / Float(1 << 24)
        }

        mutating func next() -> SIMD3<Float> {
            SIMD3(random() - random(), random() - random(), random() - random())
        }
    }
}

/// The grounds made so far. A cover that comes back into view has its ground at once.
@MainActor
private final class CoverGrounds {
    static let shared = CoverGrounds()

    private final class Key: NSObject {
        let url: URL
        let ground: CoverGround

        init(url: URL, ground: CoverGround) {
            self.url = url
            self.ground = ground
        }

        override var hash: Int { url.hashValue ^ ground.hashValue }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return url == other.url && ground == other.ground
        }
    }

    private let pictures = NSCache<Key, CGImage>()

    private init() { pictures.countLimit = 24 }

    func known(_ ground: CoverGround, of url: URL) -> CGImage? {
        pictures.object(forKey: Key(url: url, ground: ground))
    }

    func picture(_ ground: CoverGround, of url: URL) async -> CGImage? {
        if let known = known(ground, of: url) { return known }
        guard let cover = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: 64) else { return nil }
        let picture = await Task.detached(priority: .userInitiated) { ground.picture(of: cover) }.value
        if let picture { pictures.setObject(picture, forKey: Key(url: url, ground: ground)) }
        return picture
    }
}

/// A cover's ground, faded in once it is there. Without one there is nothing, and what lies behind shows.
struct CoverGroundView: View {
    let url: URL?
    let ground: CoverGround
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Shown?

    private struct Shown {
        let url: URL
        let ground: CoverGround
        let picture: CGImage
    }

    private struct Request: Equatable {
        let url: URL?
        let ground: CoverGround
    }

    init(url: URL?, ground: CoverGround) {
        self.url = url
        self.ground = ground
        let known = url.flatMap { url in
            CoverGrounds.shared.known(ground, of: url).map { Shown(url: url, ground: ground, picture: $0) }
        }
        _shown = State(initialValue: known)
    }

    var body: some View {
        ZStack {
            // Another cover's colors stay until the new ones are there. Those for the other appearance go at once.
            if let shown, shown.ground == ground {
                Image(decorative: shown.picture, scale: 1)
                    .resizable()
                    .id(shown.url)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: shown?.url)
        .task(id: Request(url: url, ground: ground)) {
            guard let url else {
                shown = nil
                return
            }
            guard let picture = await CoverGrounds.shared.picture(ground, of: url), !Task.isCancelled else { return }
            shown = Shown(url: url, ground: ground, picture: picture)
        }
    }
}
