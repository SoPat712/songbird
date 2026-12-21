import CoreGraphics
import CoreImage
import Foundation

struct AmbientTexture: Sendable, Equatable {
    let patches: [CGImage]
    let colorStrength: Double
    let darkestLuminance: Double
    let brightestLuminance: Double
    /// The cover's boldest color, which a hit tints the field toward (`AmbientBeatColors.flash`).
    var boldColor: AmbientColorTreatment.RGB? = nil
    /// A lighter and a darker tone of a flat cover's own color, moving over it (`AmbientTextureProcessor.tones`).
    var tones: [AmbientColorTreatment.RGB] = []

    /// The same prepared images, not images that happen to look alike: a cover is prepared once and kept.
    static func == (first: AmbientTexture, second: AmbientTexture) -> Bool {
        first.patches.count == second.patches.count && zip(first.patches, second.patches).allSatisfy { $0 === $1 }
            && first.colorStrength == second.colorStrength
    }
}

actor AmbientTextureProcessor {
    static let shared = AmbientTextureProcessor()

    private var context: CIContext?
    private var grainImage: CGImage?

    func prepare(_ image: CGImage) throws -> AmbientTexture {
        try Task.checkCancellation()
        let side = 48
        let pixels = try samples(of: image, side: side)
        let crops = selectedCrops(in: pixels, side: side)
        let context = renderingContext()
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { throw URLError(.cannotDecodeContentData) }
        var patches: [CGImage] = []
        var darkest = 1.0
        var brightest = 0.0
        for crop in crops {
            try Task.checkCancellation()
            var bytes: [UInt8] = []
            bytes.reserveCapacity(crop.side * crop.side * 4)
            for y in crop.y..<(crop.y + crop.side) {
                for x in crop.x..<(crop.x + crop.side) {
                    let color = AmbientColorTreatment.deepened(pixels[y * side + x])
                    darkest = min(darkest, color.luminance)
                    brightest = max(brightest, color.luminance)
                    bytes.append(contentsOf: [
                        UInt8((color.red * 255).rounded()), UInt8((color.green * 255).rounded()),
                        UInt8((color.blue * 255).rounded()), 255,
                    ])
                }
            }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                let patch = CGImage(
                    width: crop.side, height: crop.side, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: crop.side * 4, space: colorSpace,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                        .union(.byteOrder32Big),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                )
            else { throw URLError(.cannotDecodeContentData) }
            let source = CIImage(cgImage: patch)
            // Soften adjacent grid cells, never average the entire cover into one color.
            let softened = source.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.85])
                .cropped(to: source.extent)
            guard
                let output = context.createCGImage(
                    softened, from: source.extent, format: .RGBA8, colorSpace: colorSpace)
            else {
                throw URLError(.cannotDecodeContentData)
            }
            patches.append(output)
        }
        try Task.checkCancellation()
        let saturation = crops.prefix(3).map(\.color.saturation).max() ?? 0
        let tones = AmbientTones.tones(pixels.map(AmbientColorTreatment.deepened), side: side)
        for tone in tones {
            darkest = min(darkest, tone.luminance)
            brightest = max(brightest, tone.luminance)
        }
        return AmbientTexture(
            patches: patches, colorStrength: min(1, max(0, (saturation - 0.04) / 0.18)),
            darkestLuminance: max(0, darkest - 0.01), brightestLuminance: min(1, brightest + 0.01),
            boldColor: crops.first.map { AmbientColorTreatment.deepened($0.color) }, tones: tones
        )
    }

    func grain() -> CGImage? {
        if let grainImage { return grainImage }
        let side = 128
        var state: UInt32 = 0x7A31_C9E5
        let bytes = (0..<(side * side)).map { _ -> UInt8 in
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return state & 1 == 0 ? 0 : 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let image = CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
        grainImage = image
        return image
    }

    private func renderingContext() -> CIContext {
        if let context { return context }
        let created = CIContext(options: [.cacheIntermediates: false])
        context = created
        return created
    }

    private func samples(of image: CGImage, side: Int) throws -> [AmbientColorTreatment.RGB] {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { throw URLError(.cannotDecodeContentData) }
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side,
                    bitsPerComponent: 8, bytesPerRow: side * 4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                )
            else { return false }
            let bounds = CGRect(x: 0, y: 0, width: side, height: side)
            context.setFillColor(CGColor(gray: 0.04, alpha: 1))
            context.fill(bounds)
            context.interpolationQuality = .high
            context.draw(image, in: bounds)
            return true
        }
        guard drawn else { throw URLError(.cannotDecodeContentData) }
        return stride(from: 0, to: bytes.count, by: 4).map { offset in
            AmbientColorTreatment.RGB(
                red: Double(bytes[offset]) / 255, green: Double(bytes[offset + 1]) / 255,
                blue: Double(bytes[offset + 2]) / 255
            )
        }
    }

    private struct Crop {
        let x: Int
        let y: Int
        let side: Int
        let color: AmbientColorTreatment.RGB
        let vividness: Double
        let luminance: Double
    }

    private func selectedCrops(in pixels: [AmbientColorTreatment.RGB], side: Int) -> [Crop] {
        let cropSide = side / 3
        var origins = Array(stride(from: 0, through: side - cropSide, by: cropSide / 3))
        if origins.last != side - cropSide { origins.append(side - cropSide) }
        var candidates: [Crop] = []
        for y in origins {
            for x in origins {
                var red = 0.0
                var green = 0.0
                var blue = 0.0
                var weight = 0.0
                var luminance = 0.0
                for row in y..<(y + cropSide) {
                    for column in x..<(x + cropSide) {
                        let color = pixels[row * side + column]
                        let vividness = color.chroma * sqrt(max(color.red, color.green, color.blue))
                        let contribution = 0.001 + vividness
                        red += color.red * contribution
                        green += color.green * contribution
                        blue += color.blue * contribution
                        weight += contribution
                        luminance += color.luminance
                    }
                }
                let area = Double(cropSide * cropSide)
                candidates.append(
                    Crop(
                        x: x, y: y, side: cropSide,
                        color: .init(red: red / weight, green: green / weight, blue: blue / weight),
                        vividness: weight / area, luminance: luminance / area
                    ))
            }
        }
        var selected: [Crop] = []
        for _ in 0..<3 {
            guard
                let index = candidates.indices.max(by: {
                    cropScore(candidates[$0], apartFrom: selected, side: side)
                        < cropScore(candidates[$1], apartFrom: selected, side: side)
                })
            else { break }
            selected.append(candidates.remove(at: index))
        }
        if let shadow = candidates.min(by: { $0.luminance < $1.luminance }) { selected.append(shadow) }
        return selected
    }

    private func cropScore(_ crop: Crop, apartFrom selected: [Crop], side: Int) -> Double {
        guard !selected.isEmpty else { return crop.vividness }
        var separation = Double.greatestFiniteMagnitude
        for other in selected {
            // Normalize by brightness so a small gold patch wins over another bright green.
            let first = max(0.001, max(crop.color.red, crop.color.green, crop.color.blue))
            let second = max(0.001, max(other.color.red, other.color.green, other.color.blue))
            let colorDistance =
                abs(crop.color.red / first - other.color.red / second)
                + abs(crop.color.green / first - other.color.green / second)
                + abs(crop.color.blue / first - other.color.blue / second)
            let distance = hypot(Double(crop.x - other.x), Double(crop.y - other.y)) / Double(side)
            separation = min(separation, (0.12 + colorDistance) * (0.2 + min(1, distance * 3)))
        }
        return crop.vividness * separation
    }
}
