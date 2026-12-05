import Foundation

enum ArtworkColorMath {
    struct RGB: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double

        static let black = RGB(red: 0, green: 0, blue: 0)
        static let white = RGB(red: 1, green: 1, blue: 1)
        static let nearBlack = RGB(red: 0.05, green: 0.05, blue: 0.05)
    }

    struct Pixel: Sendable {
        let color: RGB
        let alpha: Double
    }

    struct Palette: Equatable, Sendable {
        let background: RGB
        let isDark: Bool
    }

    private struct HistogramBin {
        var red = 0.0
        var green = 0.0
        var blue = 0.0
        var weight = 0.0

        mutating func add(_ pixel: Pixel) {
            red += pixel.color.red * pixel.alpha
            green += pixel.color.green * pixel.alpha
            blue += pixel.color.blue * pixel.alpha
            weight += pixel.alpha
        }

        var color: RGB { RGB(red: red / weight, green: green / weight, blue: blue / weight) }
    }

    static func relativeLuminance(_ color: RGB) -> Double {
        func linear(_ channel: Double) -> Double {
            let value = min(1, max(0, channel))
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    static func contrastRatio(_ first: RGB, _ second: RGB) -> Double {
        let firstLuminance = relativeLuminance(first)
        let secondLuminance = relativeLuminance(second)
        return (max(firstLuminance, secondLuminance) + 0.05) / (min(firstLuminance, secondLuminance) + 0.05)
    }

    static func darkened(_ color: RGB, minimumContrast: Double = 4.5) -> RGB {
        adjusted(color, toward: .black, foreground: .white, minimumContrast: minimumContrast)
    }

    static func lightened(_ color: RGB, minimumContrast: Double = 4.5) -> RGB {
        adjusted(color, toward: .white, foreground: .nearBlack, minimumContrast: minimumContrast)
    }

    static func palette(for color: RGB) -> Palette {
        let dark = darkened(color)
        let light = lightened(color)
        if distanceSquared(color, dark) <= distanceSquared(color, light) {
            return Palette(background: dark, isDark: true)
        }
        return Palette(background: light, isDark: false)
    }

    static func dominantColor(in pixels: [Pixel]) -> RGB? {
        let visible = pixels.filter { $0.alpha >= 0.5 }
        let midtones = visible.filter {
            let color = $0.color
            return max(color.red, color.green, color.blue) > 0.1
                && min(color.red, color.green, color.blue) < 0.92
        }
        let candidates = midtones.isEmpty ? visible : midtones
        var histogram: [Int: HistogramBin] = [:]
        for pixel in candidates {
            let hsl = hsl(pixel.color)
            let hue = hsl.saturation < 0.1 ? 24 : min(23, Int(hsl.hue * 24))
            let lightness = min(7, Int(hsl.lightness * 8))
            let saturation = min(3, Int(hsl.saturation * 4))
            let key = hue * 32 + lightness * 4 + saturation
            histogram[key, default: HistogramBin()].add(pixel)
        }
        let dominant = histogram.sorted {
            $0.value.weight == $1.value.weight ? $0.key < $1.key : $0.value.weight > $1.value.weight
        }.first
        return dominant?.value.color
    }

    private static func adjusted(_ color: RGB, toward target: RGB, foreground: RGB, minimumContrast: Double) -> RGB {
        guard contrastRatio(color, foreground) < minimumContrast else { return color }
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<32 {
            let amount = (lower + upper) / 2
            if contrastRatio(blend(color, target, amount: amount), foreground) >= minimumContrast {
                upper = amount
            } else {
                lower = amount
            }
        }
        return blend(color, target, amount: upper)
    }

    private static func blend(_ color: RGB, _ target: RGB, amount: Double) -> RGB {
        RGB(
            red: color.red + (target.red - color.red) * amount,
            green: color.green + (target.green - color.green) * amount,
            blue: color.blue + (target.blue - color.blue) * amount
        )
    }

    private static func distanceSquared(_ first: RGB, _ second: RGB) -> Double {
        pow(first.red - second.red, 2) + pow(first.green - second.green, 2) + pow(first.blue - second.blue, 2)
    }

    private static func hsl(_ color: RGB) -> (hue: Double, saturation: Double, lightness: Double) {
        let maximum = max(color.red, color.green, color.blue)
        let minimum = min(color.red, color.green, color.blue)
        let delta = maximum - minimum
        let lightness = (maximum + minimum) / 2
        guard delta > 0 else { return (0, 0, lightness) }
        let saturation = delta / (1 - abs(2 * lightness - 1))
        var hue: Double
        if maximum == color.red {
            hue = (color.green - color.blue) / delta
        } else if maximum == color.green {
            hue = (color.blue - color.red) / delta + 2
        } else {
            hue = (color.red - color.green) / delta + 4
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, saturation, lightness)
    }
}
