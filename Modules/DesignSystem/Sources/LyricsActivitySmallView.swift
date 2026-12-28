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
    static func field(of cover: CGImage) -> CGImage? {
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
                let color = (0..<3).map { linear(Double(bytes[pixel * 4 + $0]) / 255) }
                let light = 0.2126 * color[0] + 0.7152 * color[1] + 0.0722 * color[2]
                let scale = light > mostLight ? mostLight / light : 1
                for part in 0..<3 { bytes[pixel * 4 + part] = UInt8(encoded(color[part] * scale) * 255) }
            }
            guard let few = small.makeImage(),
                let large = CGContext(
                    data: nil, width: columns * 12, height: rows * 12, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return nil }
            large.interpolationQuality = .high
            large.draw(few, in: CGRect(x: 0, y: 0, width: columns * 12, height: rows * 12))
            return large.makeImage()
        }
    }

    static let mostLight = 0.16

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ value: Double) -> Double {
        min(1, max(0, value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055))
    }
}
