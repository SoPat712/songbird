import Foundation

enum AmbientTones {
    /// Two tones of the cover's own color for a cover that is one flat color over large areas, a pale pink with
    /// fine lettering say: its crops all came out the same shade, and the field moved without anything to show it.
    /// Measured on the cover's colors as the field shows them, in 8 × 8 blocks: a flat cover's blocks stay within
    /// 0.05 of their average, covers with any broad shapes or second color 0.2 and more. None for those.
    static func tones(_ deepened: [AmbientColorTreatment.RGB], side: Int) -> [AmbientColorTreatment.RGB] {
        let block = 8
        guard side % block == 0, deepened.count == side * side else { return [] }
        var means: [AmbientColorTreatment.RGB] = []
        for top in stride(from: 0, to: side, by: block) {
            for left in stride(from: 0, to: side, by: block) {
                var red = 0.0
                var green = 0.0
                var blue = 0.0
                for y in top..<(top + block) {
                    for x in left..<(left + block) {
                        let color = deepened[y * side + x]
                        red += color.red
                        green += color.green
                        blue += color.blue
                    }
                }
                let count = Double(block * block)
                means.append(.init(red: red / count, green: green / count, blue: blue / count))
            }
        }
        let count = Double(means.count)
        let mean = AmbientColorTreatment.RGB(
            red: means.map(\.red).reduce(0, +) / count, green: means.map(\.green).reduce(0, +) / count,
            blue: means.map(\.blue).reduce(0, +) / count
        )
        var spread = 0.0
        for block in means {
            let red: Double = block.red - mean.red
            let green: Double = block.green - mean.green
            let blue: Double = block.blue - mean.blue
            spread = max(spread, (red * red + green * green + blue * blue).squareRoot())
        }
        guard spread < 0.10 else { return [] }
        // Lighter as far as white lyrics stay clear of it without much of the scrim, darker by half.
        return [
            withLuminance(mean, 0.14),
            withLuminance(mean, mean.luminance * 0.45),
        ]
    }

    private static func withLuminance(_ color: AmbientColorTreatment.RGB, _ target: Double) -> AmbientColorTreatment.RGB
    {
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<20 {
            let middle = (lower + upper) / 2
            let candidate = AmbientColorTreatment.adjusted(color, saturation: color.saturation, lightness: middle)
            if candidate.luminance > target { upper = middle } else { lower = middle }
        }
        return AmbientColorTreatment.adjusted(color, saturation: color.saturation, lightness: lower)
    }
}
