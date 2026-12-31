import Foundation

/// How the ground behind a page's header lies: what part of a cover's colors it shows, and where it ends.
public enum ArtworkGroundShape: Hashable, Sendable {
    /// A phone held upright: the cover in the middle and the words under it.
    case upright
    /// A tablet's page, or a phone on its side: the words stand beside the cover, high up.
    case wide
    /// A column beside the songs, from the top of the screen to its foot. It is made a little wider than the column and is
    /// gone where the songs' names begin: their quiet lines are too weak for a colored ground.
    case column

    /// How far the last of a column's colors reach over its edge, in points.
    public static let pastColumn: Double = 64

    /// The picture's size in pixels. It is drawn enlarged; there is no detail in it to lose.
    var pixels: (width: Int, height: Int) {
        switch self {
        case .upright: (201, 300)
        case .wide: (404, 235)
        case .column: (224, 400)
        }
    }

    /// The ground this was made for, in points: how much of the cover's colors shows depends on its proportions.
    private var points: (width: Double, height: Double) {
        switch self {
        case .upright: (402, 600)
        case .wide: (808, 470)
        case .column: (448, 810)
        }
    }

    /// The part of a square cover that shows, from 0 to 1. The cover is drawn larger than the ground, so that its edges,
    /// often a plain margin, stay outside.
    var crop: (x: ClosedRange<Double>, y: ClosedRange<Double>) {
        let side = max(1.6 * points.width, 1.36 * points.height)
        let width = points.width / side / 2
        let height = points.height / side / 2
        return (0.5 - width...0.5 + width, 0.5 - height...0.5 + height)
    }

    /// How far each color flows into its neighbours, as a share of the cover's side.
    var blur: Double { self == .upright ? 0.066 : 0.055 }

    /// Where the ground begins to give way to the page, from 0 at its top to 1 at its foot.
    private var solid: Double {
        switch self {
        case .upright: 0.45
        case .wide: 0.42
        case .column: 0.7
        }
    }

    /// How much of the ground shows at this height. Slow at both ends: where a straight gradient begins, a pale cover
    /// shows a line.
    func opacity(at height: Double) -> Double {
        let gone = min(1, max(0, (height - solid) / (1 - solid)))
        return 1 - gone * gone * (3 - 2 * gone)
    }

    /// How much of it shows this far across, from 0 at the left to 1 at the right.
    func opacity(across part: Double) -> Double {
        guard self == .column else { return 1 }
        let solid = 0.7
        let gone = min(1, max(0, (part - solid) / (1 - solid)))
        return 1 - gone * gone * (3 - 2 * gone)
    }

    /// How light a dark ground may be at the most, as relative luminance: a clock and a button's symbol in white read on
    /// 0.16, the quieter lines of a header (`ArtworkGroundMath.quiet`) need 0.1. Upright those lie where the ground has
    /// begun to fade.
    func lightest(at height: Double) -> Double {
        guard self == .upright else { return 0.1 }
        let down = min(1, max(0, height / 0.6))
        return 0.16 - 0.06 * down
    }
}

/// The colors behind a page's header, from the cover's own: deep on a dark page and pale on a light one, so that words
/// in the page's own black or white read on every cover.
enum ArtworkGroundMath {
    typealias RGB = ArtworkColorMath.RGB

    /// How strong the header's quieter lines are, as a share of the name's black or white.
    static let quiet = 0.75
    /// How dark a light page's ground may be at the most. Lighter than the words need: it should stay pale.
    static let darkest = 0.56

    /// One color of the cover as the ground shows it.
    static func ground(_ color: RGB, isDark: Bool, lightest: Double = 0.16) -> RGB {
        let lively = saturated(color, by: 1.35)
        if isDark {
            let dimmed = scaled(lively, by: 0.66)
            let light = ArtworkColorMath.relativeLuminance(dimmed)
            // Bends toward the limit and never reaches it: a hard limit would turn a pale cover's flow into one flat patch.
            let wanted = light / pow(1 + pow(light / lightest, 4), 0.25)
            return light > 0 ? linearlyScaled(dimmed, by: wanted / light) : dimmed
        }
        let pale = RGB(
            red: 0.38 + 0.62 * min(1, lively.red * 1.22), green: 0.38 + 0.62 * min(1, lively.green * 1.22),
            blue: 0.38 + 0.62 * min(1, lively.blue * 1.22))
        let light = ArtworkColorMath.relativeLuminance(pale)
        let missing = 1 - light
        let room = 1 - darkest
        let wanted = 1 - missing / pow(1 + pow(missing / room, 4), 0.25)
        return missing > 0 ? linearlyMixed(pale, withWhite: (wanted - light) / missing) : pale
    }

    /// The whole ground as a bitmap, eight bits a part, premultiplied: `width` × `height` pixels, first row at the top.
    ///
    /// Each value is rounded up or down by chance instead of to the nearest step. A deep color's next step is a difference
    /// one sees, and enlarged to the screen's width each step was a band with an edge.
    static func bitmap(of cover: [RGB], side: Int, shape: ArtworkGroundShape, isDark: Bool) -> [UInt8] {
        let (width, height) = shape.pixels
        precondition(cover.count == side * side)
        let soft = blurred(cover, side: side, sigma: shape.blur * Double(side))
        let crop = shape.crop
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var chance = Chance()
        // Every eighth row and column takes its color from the cover, the ones between from those: the flow is slower.
        let step = 8
        let columns = (width - 1) / step + 2
        let across = (0..<width).map { shape.opacity(across: Double($0) / Double(width - 1)) }
        func colors(row: Int) -> [RGB] {
            let down = Double(row) / Double(height - 1)
            let y = crop.y.lowerBound + min(1, down) * (crop.y.upperBound - crop.y.lowerBound)
            return (0..<columns).map { column in
                let along = min(1, Double(column * step) / Double(width - 1))
                let x = crop.x.lowerBound + along * (crop.x.upperBound - crop.x.lowerBound)
                return ground(
                    sample(soft, side: side, x: x, y: y), isDark: isDark, lightest: shape.lightest(at: min(1, down)))
            }
        }
        var above = colors(row: 0)
        var below = colors(row: step)
        var offset = 0
        for row in 0..<height {
            if row > 0, row % step == 0 {
                above = below
                below = colors(row: row + step)
            }
            let down = Double(row % step) / Double(step)
            let atRow = shape.opacity(at: Double(row) / Double(height - 1))
            for column in 0..<width {
                let opacity = atRow * across[column]
                let left = column / step
                let along = Double(column % step) / Double(step)
                let color = mixed(
                    mixed(above[left], above[left + 1], along), mixed(below[left], below[left + 1], along), down)
                let alpha = opacity >= 1 ? 255 : min(255, (opacity * 255 + chance.next()).rounded(.down))
                bytes[offset] = UInt8(min(alpha, (color.red * opacity * 255 + chance.next()).rounded(.down)))
                bytes[offset + 1] = UInt8(min(alpha, (color.green * opacity * 255 + chance.next()).rounded(.down)))
                bytes[offset + 2] = UInt8(min(alpha, (color.blue * opacity * 255 + chance.next()).rounded(.down)))
                bytes[offset + 3] = UInt8(alpha)
                offset += 4
            }
        }
        return bytes
    }

    /// The same numbers in the same order each time, so that a cover has one ground.
    private struct Chance {
        private var state: UInt64 = 0x9E37_79B9_7F4A_7C15

        mutating func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) * 0x1p-53
        }
    }

    private static func blurred(_ colors: [RGB], side: Int, sigma: Double) -> [RGB] {
        let reach = max(1, Int((sigma * 3).rounded(.up)))
        var weights = (-reach...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let sum = weights.reduce(0, +)
        weights = weights.map { $0 / sum }
        func pass(_ source: [RGB], along step: Int, across lines: Int) -> [RGB] {
            var result = source
            for line in 0..<side {
                for place in 0..<side {
                    var red = 0.0
                    var green = 0.0
                    var blue = 0.0
                    for (index, weight) in weights.enumerated() {
                        // Past the edge the edge's own color goes on.
                        let from = min(side - 1, max(0, place + index - reach))
                        let color = source[line * lines + from * step]
                        red += color.red * weight
                        green += color.green * weight
                        blue += color.blue * weight
                    }
                    result[line * lines + place * step] = RGB(red: red, green: green, blue: blue)
                }
            }
            return result
        }
        return pass(pass(colors, along: 1, across: side), along: side, across: 1)
    }

    private static func sample(_ colors: [RGB], side: Int, x: Double, y: Double) -> RGB {
        let column = min(Double(side - 1), max(0, x * Double(side) - 0.5))
        let row = min(Double(side - 1), max(0, y * Double(side) - 0.5))
        let left = min(side - 2, Int(column))
        let top = min(side - 2, Int(row))
        let along = column - Double(left)
        let start = top * side + left
        return mixed(
            mixed(colors[start], colors[start + 1], along),
            mixed(colors[start + side], colors[start + side + 1], along), row - Double(top))
    }

    private static func mixed(_ first: RGB, _ second: RGB, _ amount: Double) -> RGB {
        RGB(
            red: first.red + (second.red - first.red) * amount,
            green: first.green + (second.green - first.green) * amount,
            blue: first.blue + (second.blue - first.blue) * amount)
    }

    private static func saturated(_ color: RGB, by amount: Double) -> RGB {
        let grey = 0.213 * color.red + 0.715 * color.green + 0.072 * color.blue
        func part(_ value: Double) -> Double { min(1, max(0, grey + (value - grey) * amount)) }
        return RGB(red: part(color.red), green: part(color.green), blue: part(color.blue))
    }

    private static func scaled(_ color: RGB, by amount: Double) -> RGB {
        RGB(red: color.red * amount, green: color.green * amount, blue: color.blue * amount)
    }

    /// Less light of the same color, so its luminance changes by exactly this much.
    private static func linearlyScaled(_ color: RGB, by amount: Double) -> RGB {
        func part(_ value: Double) -> Double { encoded(linear(value) * amount) }
        return RGB(red: part(color.red), green: part(color.green), blue: part(color.blue))
    }

    private static func linearlyMixed(_ color: RGB, withWhite amount: Double) -> RGB {
        func part(_ value: Double) -> Double {
            let light = linear(value)
            return encoded(light + (1 - light) * amount)
        }
        return RGB(red: part(color.red), green: part(color.green), blue: part(color.blue))
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ value: Double) -> Double {
        value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }
}
