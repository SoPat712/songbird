import CoreGraphics
import SongbirdModels
import SwiftUI

/// The lyric on the car's Dashboard and in the Apple Watch's Smart Stack: the line being sung as large as it fits, with
/// its translation or the next line beneath, on the cover's colors. Read at a glance, so nothing else is here; the
/// car shows the song and its buttons beside it.
public struct LyricsActivitySmallView: View {
    let display: LyricsActivityDisplay
    let cover: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(display: LyricsActivityDisplay, cover: CGImage?) {
        self.display = display
        self.cover = cover
    }

    public var body: some View {
        Group {
            if display.showsLyrics {
                lines
                    .id(display.isBreak ? "•" : display.line ?? "")
                    .transition(reduceMotion ? .opacity : .push(from: .bottom))
            } else {
                HStack(spacing: 10) {
                    LyricsActivityCoverView(image: cover, side: 46)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: MediaTitleFormatting.song(display.title))
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                        Text(verbatim: MediaTitleFormatting.artist(display.artist))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                }
            }
        }
        .opacity(display.isPlaying || display.isStale ? 1 : 0.6)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { LyricsActivityBackdrop(cover: cover) }
        .clipped()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }

    /// Two rows of text at the largest size both fit in; a long line takes the second row's place, and shrinks last.
    private var lines: some View {
        ViewThatFits(in: .vertical) {
            block(line: 21, second: 14)
            block(line: 17, second: 13)
            line(21)
            line(17)
            line(17).lineLimit(3).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func block(line size: CGFloat, second: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            line(size)
            if let text = display.secondLine {
                Text(verbatim: text)
                    .font(.system(size: second, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .accessibilityLabel(
                        text == LyricsActivityText.breakMark ? Text("Instrumental next") : Text(verbatim: text))
            }
        }
    }

    private func line(_ size: CGFloat) -> some View {
        Text(verbatim: display.isBreak ? LyricsActivityText.breakMark : display.line ?? "")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(.white)
            .accessibilityLabel(display.isBreak ? Text("Instrumental") : Text(verbatim: display.line ?? ""))
    }
}

/// The cover's own colors, softened into a field dark enough for white text.
struct LyricsActivityBackdrop: View {
    let cover: CGImage?

    var body: some View {
        if let field = cover.flatMap({ Self.field(of: $0) }) {
            Image(decorative: field, scale: 1)
                .resizable()
                .interpolation(.high)
        } else {
            LinearGradient(
                colors: [Color(red: 0.3, green: 0.24, blue: 0.5), Color(red: 0.13, green: 0.1, blue: 0.24)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// The cover drawn a few pixels large and spread out again. Each of them is darkened to where white text keeps a
    /// contrast of about five to one, so a white cover becomes a gray field and a dark one stays as it is.
    nonisolated static func field(of cover: CGImage) -> CGImage? {
        let columns = 5
        let rows = 4
        var pixels = [UInt8](repeating: 255, count: columns * rows * 4)
        return pixels.withUnsafeMutableBytes { bytes -> CGImage? in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let small = CGContext(
                    data: bytes.baseAddress, width: columns, height: rows, bitsPerComponent: 8,
                    bytesPerRow: columns * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return nil }
            small.interpolationQuality = .high
            small.draw(cover, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            for pixel in 0..<(columns * rows) {
                let mean = (0..<3).map { linear(Double(bytes[pixel * 4 + $0]) / 255) }
                let light = 0.2126 * mean[0] + 0.7152 * mean[1] + 0.0722 * mean[2]
                let color = vivid(mean, light: light)
                let scale = light > mostLight ? mostLight / light : 1
                for part in 0..<3 { bytes[pixel * 4 + part] = UInt8(encoded(color[part] * scale) * 255) }
            }
            return spread(bytes, columns: columns, rows: rows, space: space)
        }
    }

    /// The few colors blended into one another without an edge anywhere. The system's own scaling left each of them
    /// standing as a square. Every blended color lies between those around it, so none is lighter than they are.
    private nonisolated static func spread(
        _ colors: UnsafeMutableRawBufferPointer, columns: Int, rows: Int, space: CGColorSpace
    ) -> CGImage? {
        let width = 60
        let height = 40
        let across = (0..<width).map { weights(at: (Double($0) + 0.5) / Double(width), of: columns) }
        let down = (0..<height).map { weights(at: (Double($0) + 0.5) / Double(height), of: rows) }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                for part in 0..<3 {
                    var value = 0.0
                    for (row, high) in down[y] {
                        for (column, wide) in across[x] {
                            value += high * wide * Double(colors[(row * columns + column) * 4 + part])
                        }
                    }
                    pixels[(y * width + x) * 4 + part] = UInt8(min(255, max(0, value)))
                }
            }
        }
        return pixels.withUnsafeMutableBytes { bytes in
            CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }

    /// How much each of `count` colors in a row weighs at a place from 0 to 1: a cubic B-spline over the four nearest,
    /// with the outermost one going on past the edge.
    private nonisolated static func weights(at place: Double, of count: Int) -> [(index: Int, weight: Double)] {
        let position = place * Double(count) - 0.5
        let first = Int(position.rounded(.down))
        let t = position - Double(first)
        let shares = [
            (1 - t) * (1 - t) * (1 - t) / 6,
            (3 * t * t * t - 6 * t * t + 4) / 6,
            (-3 * t * t * t + 3 * t * t + 3 * t + 1) / 6,
            t * t * t / 6,
        ]
        return shares.enumerated().map { (min(count - 1, max(0, first - 1 + $0.offset)), $0.element) }
    }

    nonisolated static let mostLight = 0.16

    /// The colors of a whole cover averaged come out muddy. Each is moved away from the gray that is as light as it is,
    /// as far as it can go without another one leaving the range, which keeps its lightness.
    private nonisolated static func vivid(_ color: [Double], light: Double) -> [Double] {
        let strength = color.reduce(1.6) { least, part in
            let away = part - light
            guard abs(away) > 0.000_1 else { return least }
            return min(least, away > 0 ? (1 - light) / away : light / -away)
        }
        return color.map { light + ($0 - light) * max(1, strength) }
    }

    private nonisolated static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private nonisolated static func encoded(_ value: Double) -> Double {
        min(1, max(0, value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055))
    }
}
