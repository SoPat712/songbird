import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
private typealias SystemFont = UIFont
#else
import AppKit
private typealias SystemFont = NSFont
#endif

/// A picture with a few lines of a song in the player's lyric type, its cover, its name and its artist. It is drawn
/// with Core Text, away from the main thread, and what the picker shows is the very picture that is shared.
struct LyricsPicture: Sendable {
    enum Layout: Sendable {
        /// The cover small beside the song's name, and the lines large under it.
        case words
        /// The cover large, and the lines centered under it.
        case cover

        /// `-SongbirdDebugLyricsPicture cover` draws the second layout, to compare the two.
        static let current: Layout = {
            #if DEBUG
            UserDefaults.standard.string(forKey: "SongbirdDebugLyricsPicture") == "cover" ? .cover : .words
            #else
            .words
            #endif
        }()
    }

    static let size = CGSize(width: 1080, height: 1350)
    /// The song's name and the artist are read at this strength of white or more on every ground.
    static let quietText = 0.76

    let title: String
    let artist: String
    let lines: [LyricsPictureLine]
    let hasCover: Bool
    var layout = Layout.current

    /// Whether the lines have room at a size that can still be read on a phone. One line alone always goes on: it is
    /// cut short if it has to be.
    var fits: Bool { lines.count <= 1 || words(ofSize: smallestSize).height <= linesFrame.height }

    func image(cover: CGImage?, ground: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: Int(Self.size.width), height: Int(Self.size.height), bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(ground, in: CGRect(origin: .zero, size: Self.size))
        if let cover { draw(cover, in: context) }
        drawNames(in: context)
        let words = bestWords
        // The middle of the room, where one short line looks placed and six fill it.
        words.draw(in: context, x: linesFrame.minX, y: linesFrame.minY + (linesFrame.height - words.height) / 2)
        return context.makeImage()
    }

    /// The picture as a PNG with nothing in it but the picture.
    static func png(of image: CGImage) -> Data? {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? pictureOnly(data as Data) : nil
    }

    /// ImageIO writes an Exif part into every file. The size, the colors and the pixels stay.
    private static func pictureOnly(_ png: Data) -> Data {
        let kept = ["IHDR", "sRGB", "iCCP", "cICP", "gAMA", "cHRM", "IDAT", "IEND"].map { Data($0.utf8) }
        var picture = Data(png.prefix(8))
        var start = 8
        while start + 12 <= png.count {
            let length = png[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
            // A part is its length, its name, its content and a checksum.
            let end = min(start + length + 12, png.count)
            if kept.contains(png[start + 4..<start + 8]) { picture.append(png[start..<end]) }
            start = end
        }
        return picture
    }

    // MARK: Places, from the top left

    private static let margin: CGFloat = 88

    private var coverFrame: CGRect {
        switch layout {
        case .words: CGRect(x: Self.margin, y: Self.margin, width: 208, height: 208)
        case .cover: CGRect(x: (Self.size.width - 480) / 2, y: 80, width: 480, height: 480)
        }
    }

    private var linesFrame: CGRect {
        let top =
            switch layout {
            case .words: hasCover ? coverFrame.maxY + 64 : Self.margin + 170
            case .cover: hasCover ? coverFrame.maxY + 48 : 80
            }
        let bottom: CGFloat = layout == .words ? 1176 : 1084
        return CGRect(x: Self.margin, y: top, width: Self.size.width - 2 * Self.margin, height: bottom - top)
    }

    private var largestSize: CGFloat { layout == .words ? 104 : 84 }
    /// 16 points on a phone that shows the card across its whole width.
    private var smallestSize: CGFloat { 44 }

    // MARK: Cover and names

    private func draw(_ cover: CGImage, in context: CGContext) {
        var frame = coverFrame
        frame.origin.y = Self.size.height - frame.maxY
        // The app's cover corner at the size the cover has here.
        let radius = frame.width * (layout == .words ? 0.13 : 0.05)
        let shape = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let width = CGFloat(cover.width)
        let height = CGFloat(cover.height)
        let scale = max(frame.width / width, frame.height / height)
        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.draw(
            cover,
            in: CGRect(
                x: frame.midX - width * scale / 2, y: frame.midY - height * scale / 2, width: width * scale,
                height: height * scale))
        context.restoreGState()
        // A black cover would run into its own ground.
        context.addPath(shape)
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12))
        context.setLineWidth(2)
        context.strokePath()
    }

    private func drawNames(in context: CGContext) {
        let full = Self.size.width - 2 * Self.margin
        switch layout {
        case .words:
            let x = hasCover ? coverFrame.maxX + 36 : Self.margin
            let width = Self.size.width - Self.margin - x
            var names = LyricsPictureWords(width: width)
            names.add(title, size: 50, weight: .bold, mostRows: 2)
            names.add(artist, size: 40, weight: .medium, strength: Self.quietText, space: 6, mostRows: 1)
            let y = hasCover ? coverFrame.midY - names.height / 2 : Self.margin
            names.draw(in: context, x: x, y: y)
            var app = LyricsPictureWords(width: full)
            app.add("Songbird", size: 34, weight: .semibold, strength: Self.quietText)
            app.draw(in: context, x: Self.margin, y: Self.size.height - Self.margin - app.height)
        case .cover:
            var names = LyricsPictureWords(width: full)
            names.add(title, size: 40, weight: .bold, side: .middle, mostRows: 1)
            names.add(artist, size: 34, weight: .medium, strength: Self.quietText, side: .middle, space: 4, mostRows: 1)
            names.add(
                "Songbird", size: 28, weight: .semibold, strength: Self.quietText, side: .middle, space: 26,
                mostRows: 1)
            names.draw(in: context, x: Self.margin, y: Self.size.height - 56 - names.height)
        }
    }

    // MARK: Lines

    /// The lines at the largest size that has room for them and breaks no word.
    private var bestWords: LyricsPictureWords {
        var low = smallestSize
        var high = largestSize
        for text in lines.map(\.lead.text) {
            let widest = LyricsPictureWords.widestWord(in: text, size: 100, weight: .heavy)
            if widest > 0 { high = min(high, linesFrame.width / widest * 100) }
        }
        let smallest = words(ofSize: low)
        if smallest.height > linesFrame.height { return cutWords }
        guard high > low else { return smallest }
        var best = smallest
        while high - low > 1 {
            let size = ((low + high) / 2).rounded()
            let words = words(ofSize: size)
            if words.height <= linesFrame.height {
                best = words
                low = size
            } else {
                high = size
            }
        }
        return best
    }

    /// A line longer than the card has room for, cut at its end.
    private var cutWords: LyricsPictureWords {
        var words = LyricsPictureWords(width: linesFrame.width)
        guard let line = lines.first else { return words }
        words.add(
            line.lead.text, size: smallestSize, weight: .heavy, side: side(of: line),
            mostRows: LyricsPictureWords.rows(ofSize: smallestSize, in: linesFrame.height))
        return words
    }

    private func words(ofSize size: CGFloat) -> LyricsPictureWords {
        var words = LyricsPictureWords(width: linesFrame.width)
        // Sides and names tell voices apart, so they say nothing about the lines of one.
        let isDuet = Set(lines.compactMap(\.voice)).count > 1
        var voice: String?
        for (offset, line) in lines.enumerated() {
            let side = side(of: line)
            var space = offset == 0 ? 0 : size * (line.startsStanza ? 1.05 : 0.55)
            if isDuet, line.voice != voice, let name = LyricsVoiceSides.name(of: line.voice) {
                words.add(
                    name, size: max(32, size * 0.45), weight: .semibold, strength: Self.quietText, side: side,
                    space: space, mostRows: 1)
                space = size * 0.06
            }
            voice = line.voice
            for (place, part) in line.parts.enumerated() {
                let isLead = place == 0
                let partSize = isLead ? size : max(30, size * 0.62)
                words.add(
                    part.text, size: partSize, weight: isLead ? .heavy : .bold, strength: isLead ? 1 : Self.quietText,
                    side: side, space: isLead ? space : size * 0.18, isBalanced: true)
                if let translation = part.translation {
                    words.add(
                        translation, size: max(30, partSize * 0.55), weight: .bold, strength: Self.quietText,
                        side: side, space: size * 0.12, isBalanced: true)
                }
            }
        }
        return words
    }

    private func side(of line: LyricsPictureLine) -> LyricsPictureWords.Side {
        guard layout == .words else { return .middle }
        let isDuet = Set(lines.compactMap(\.voice)).count > 1
        // Arabic and Hebrew begin at the right, and so does a card with mostly such lines.
        let beginsAtRight = lines.count(where: \.readsRightToLeft) * 2 > lines.count
        return beginsAtRight != (isDuet && line.isTrailing) ? .right : .left
    }
}

/// Rows of text under each other, broken and measured by Core Text.
struct LyricsPictureWords {
    enum Side { case left, middle, right }
    enum Weight { case heavy, bold, semibold, medium }

    private struct Row {
        let line: CTLine
        let side: Side
        let width: CGFloat
        /// From the top of the block.
        let baseline: CGFloat
    }

    let width: CGFloat
    private(set) var height: CGFloat = 0
    private var rows: [Row] = []

    init(width: CGFloat) { self.width = width }

    /// The height of a row in the player's lyrics, by the size of its type.
    private static let rowHeight: CGFloat = 1.16

    static func rows(ofSize size: CGFloat, in height: CGFloat) -> Int { max(1, Int(height / (size * rowHeight))) }

    /// `isBalanced` breaks the text into rows of about the same length, so no word is left alone in the last one.
    mutating func add(
        _ text: String, size: CGFloat, weight: Weight, strength: Double = 1, side: Side = .left, space: CGFloat = 0,
        isBalanced: Bool = false, mostRows: Int = .max
    ) {
        guard !text.isEmpty else { return }
        let string = Self.string(text, size: size, weight: weight, strength: strength)
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var ranges = Self.ranges(of: string, typesetter: typesetter, width: width)
        if isBalanced, ranges.count > 1 {
            let widestWord = Self.widestWord(in: text, size: size, weight: weight)
            ranges = Self.balanced(
                ranges, of: string, typesetter: typesetter, widths: min(width, max(width / 2, widestWord))...width)
        }
        height += space
        for (index, range) in ranges.prefix(mostRows).enumerated() {
            var line = CTTypesetterCreateLine(typesetter, range)
            if index == mostRows - 1, ranges.count > mostRows {
                let rest = CFRange(
                    location: range.location, length: CFAttributedStringGetLength(string) - range.location)
                let dots = CTLineCreateWithAttributedString(
                    Self.string("…", size: size, weight: weight, strength: strength))
                line =
                    CTLineCreateTruncatedLine(
                        CTTypesetterCreateLine(typesetter, rest), Double(width), .end, dots) ?? line
            }
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let rowWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            // Letters of other scripts stand taller than the system font's own.
            let rowHeight = max(size * Self.rowHeight, ascent + descent)
            rows.append(
                Row(
                    line: line, side: side, width: rowWidth,
                    baseline: height + (rowHeight - ascent - descent) / 2 + ascent))
            height += rowHeight
        }
    }

    func draw(in context: CGContext, x: CGFloat, y: CGFloat) {
        for row in rows {
            let left =
                switch row.side {
                case .left: x
                case .middle: x + (width - row.width) / 2
                case .right: x + width - row.width
                }
            context.textPosition = CGPoint(x: left, y: CGFloat(context.height) - y - row.baseline)
            CTLineDraw(row.line, context)
        }
    }

    /// The widest word, which a size has to leave room for.
    static func widestWord(in text: String, size: CGFloat, weight: Weight) -> CGFloat {
        var widest: CGFloat = 0
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, _ in
            guard let word else { return }
            let line = CTLineCreateWithAttributedString(string(word, size: size, weight: weight, strength: 1))
            widest = max(widest, CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        // A bracket or a comma goes with its word and isn't counted in it.
        return widest * 1.06
    }

    private static func string(_ text: String, size: CGFloat, weight: Weight, strength: Double) -> CFAttributedString {
        let weight: SystemFont.Weight =
            switch weight {
            case .heavy: .heavy
            case .bold: .bold
            case .semibold: .semibold
            case .medium: .medium
            }
        let font = SystemFont.systemFont(ofSize: size, weight: weight) as CTFont
        let color = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: strength)
        return CFAttributedStringCreate(
            nil, text as CFString,
            [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary)
    }

    /// The rows without the spaces they are broken at, which would push a row away from the right.
    private static func ranges(of string: CFAttributedString, typesetter: CTTypesetter, width: CGFloat) -> [CFRange] {
        let text = CFAttributedStringGetString(string) as NSString
        var ranges: [CFRange] = []
        var start = 0
        while start < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            var shown = count
            while shown > 1, text.character(at: start + shown - 1) == 0x20 { shown -= 1 }
            ranges.append(CFRange(location: start, length: shown))
            start += count
        }
        return ranges
    }

    /// The same number of rows in the least width that has room for them.
    private static func balanced(
        _ ranges: [CFRange], of string: CFAttributedString, typesetter: CTTypesetter, widths: ClosedRange<CGFloat>
    ) -> [CFRange] {
        var best = ranges
        var narrow = widths.lowerBound
        var wide = widths.upperBound
        while wide - narrow > 8 {
            let middle = (narrow + wide) / 2
            let tried = Self.ranges(of: string, typesetter: typesetter, width: middle)
            if tried.count > ranges.count {
                narrow = middle
            } else {
                best = tried
                wide = middle
            }
        }
        return best
    }
}
