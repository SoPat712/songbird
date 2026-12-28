#if DEBUG
import CoreGraphics
import DesignSystem
import SwiftUI

/// `fixture-lyrics-activity`: the Lock Screen's lyric and the opened Dynamic Island in every awkward case side by
/// side, drawn with the widget's own views, to check them on the simulator (which can't show the Lock Screen to a
/// script), three cases a page: `fixture-lyrics-activity:2` is the third page, `:L0` the first at an accessibility
/// text size.
struct LyricsActivityFixtureScreen: View {
    var query = ""

    private var isLarge: Bool { query.hasPrefix("L") }
    private var page: Int { Int(query.drop { $0 == "L" }) ?? 0 }
    static let perPage = 3

    private static let cases: [(String, LyricsActivityDisplay, Bool)] = [
        (
            "line",
            .init(
                title: "Two Moons Over Ohio", artist: "Juno Reyes", line: "Drove all night with the windows down",
                next: "Two moons over Ohio"), true
        ),
        (
            "long line",
            .init(
                title: "Two Moons Over Ohio", artist: "Juno Reyes",
                line:
                    "And every mile marker read like a name I used to know, every exit a door I never opened, every town a song",
                next: "I never learned the names of the stars"), true
        ),
        (
            "translated",
            .init(
                title: "Dos Lunas", artist: "Juno Reyes", line: "Toda la noche con las ventanas abiertas",
                next: "Dos lunas sobre el río", translation: "All night with the windows open"), true
        ),
        (
            "break",
            .init(
                title: "Two Moons Over Ohio", artist: "Juno Reyes", next: "I never learned the names of the stars",
                isBreak: true), true
        ),
        (
            "last line", .init(title: "Two Moons Over Ohio", artist: "Juno Reyes", line: "One for you, one for me"),
            false
        ),
        (
            "no lyrics",
            .init(title: "Instrumental Interlude (Live at the Fillmore)", artist: "The Night Shift Orchestra"), true
        ),
        (
            "paused",
            .init(
                title: "Two Moons Over Ohio", artist: "Juno Reyes", line: "Drove all night with the windows down",
                next: "Two moons over Ohio", isPlaying: false), true
        ),
        (
            "stale",
            .init(
                title: "Two Moons Over Ohio", artist: "Juno Reyes", line: "Drove all night with the windows down",
                isStale: true), true
        ),
        (
            "right to left",
            .init(title: "שיר", artist: "זמרת", line: "שלום עולם, הלילה אנחנו שרים", next: "مرحبا بالعالم"), false
        ),
        ("cjk", .init(title: "夜に駆ける", artist: "YOASOBI", line: "沈むように溶けてゆくように", next: "二人だけの空が広がる夜に"), true),
        (
            "emoji",
            .init(
                title: "🌙🌙", artist: "Juno Reyes & Ada Mirren feat. The Very Long Collaboration Name",
                line: "🎶 la la la 🎶 ✨", next: "(ooh, ooh)"), true
        ),
    ]

    @State private var cover: CGImage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(
                    Array(Self.cases.enumerated().dropFirst(page * Self.perPage).prefix(Self.perPage)), id: \.offset
                ) { _, item in
                    let (name, display, hasCover) = item
                    Text(verbatim: name)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.7))
                    // The Lock Screen's banner, on the system's dark glass.
                    LyricsActivityLockScreenView(display: display, cover: hasCover ? cover : nil)
                        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    // The car's Dashboard and the Watch: the two widest sizes and the narrow one.
                    LyricsActivitySmallView(display: display, cover: hasCover ? cover : nil)
                        .frame(width: 240, height: 100)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    HStack {
                        LyricsActivitySmallView(display: display, cover: hasCover ? cover : nil)
                            .frame(width: 170, height: 78)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        LyricsActivitySmallView(display: display, cover: hasCover ? cover : nil)
                            .frame(width: 152, height: 69.5)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    // The opened Dynamic Island: its regions stacked as iOS lays them out.
                    VStack(spacing: 6) {
                        HStack(alignment: .top) {
                            LyricsActivityCoverView(image: hasCover ? cover : nil, side: 52)
                            Spacer(minLength: 8)
                            LyricsActivityIslandTop(display: display).padding(.top, 4)
                            Spacer(minLength: 8)
                            LyricsActivityIslandMark(display: display).padding(.top, 4)
                        }
                        LyricsActivityLinesView(display: display, isLarge: true)
                    }
                    .padding(18)
                    .background(.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
                    // The closed island: cover, the sensor's gap, the mark.
                    HStack {
                        LyricsActivityCoverView(image: hasCover ? cover : nil, side: 24)
                        Spacer().frame(width: 126)
                        LyricsActivityIslandMark(display: display)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 37)
                    .background(.black, in: Capsule())
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
        .background(LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom))
        .dynamicTypeSize(isLarge ? .accessibility2 : .large)
        .preferredColorScheme(.dark)
        .task { cover = Self.drawCover() }
    }

    private static func drawCover() -> CGImage? {
        let side = 120
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 0.45, green: 0.08, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(CGColor(red: 0.98, green: 0.78, blue: 0.3, alpha: 1))
        context.fillEllipse(in: CGRect(x: 30, y: 46, width: 44, height: 44))
        context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.9, alpha: 1))
        context.fillEllipse(in: CGRect(x: 64, y: 30, width: 30, height: 30))
        return context.makeImage()
    }
}
#endif
