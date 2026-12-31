#if DEBUG
import LyricsKit
import SongbirdModels
import SwiftUI

/// `fixture-lyrics-picture`: the picker without a server. A query joined by dashes picks the cover (`pale`, `none`; an
/// evening one otherwise) and the words (`duet`, `long`, `arabic`, `translate`): `fixture-lyrics-picture:pale-duet`.
struct LyricsPictureFixtureScreen: View {
    let query: String
    @State private var isShown = false
    @State private var artworkURL: URL?

    private var options: Set<Substring> { Set(query.split(separator: "-")) }

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .sheet(isPresented: $isShown) {
                LyricsPictureSheet(
                    song: LibraryTrack(
                        track: PlayableTrack(
                            id: "lyrics-picture", title: options.contains("arabic") ? "قمران فوق النهر" : title,
                            artist: options.contains("arabic") ? "فرقة المثال" : "Juno Reyes & Ada Mirren",
                            artworkURL: artworkURL)),
                    line: 1, lyrics: lyrics
                )
                .environment(\.lyricsUsesFakeTranslations, options.contains("translate"))
            }
            .onAppear {
                artworkURL = options.contains("none") ? nil : DebugArtworkFile.landscape(pale: options.contains("pale"))
                isShown = true
            }
    }

    private var title: String {
        options.contains("long")
            ? "The Unreasonably Long Name of a Song About Rivers, Lanterns and Everything After" : "Two Moons Over Ohio"
    }

    private var lyrics: Lyrics {
        if options.contains("duet") { return Self.duet }
        if options.contains("arabic") { return Self.plain(Self.arabic) }
        return Self.plain(options.contains("long") ? Self.long : Self.short)
    }

    private static func plain(_ lines: [String]) -> Lyrics {
        Lyrics(
            timing: .plain,
            lines: lines.enumerated().map { LyricLine(id: $0.offset, start: nil, end: nil, text: $0.element) })
    }

    private static let short = [
        "Streetlights hum a minor key", "Paper boats along the curb", "Every window holds a moon",
        "We were louder than the rain", "", "Count the bridges back to you", "Static on the midnight radio",
        "Carry me past the county line", "All the stars forgot our names", "", "Two moons over Ohio",
        "One for you and one for me", "Two moons over Ohio", "And the river running free",
    ]

    private static let long = [
        "And if the river ever asks me where I left the lantern",
        "I will tell it that I carried it as far as anybody could",
        "Past the mill and past the orchard and the houses with their curtains drawn against the coming snow",
        "And I never once looked back to see how small the light had grown behind me on the water",
        "Until the morning came and found me standing on the other shore without a word to say",
        "So keep it burning", "Keep it burning", "Keep it burning for the last boat home",
    ]

    private static let arabic = [
        "قمران فوق النهر القديم", "نعد الجسور حتى الصباح!", "والمطر يغني على النوافذ", "", "واحد لك وواحد لي",
        "Two moons over the river",
    ]

    private static let duet = Lyrics(
        timing: .line,
        lines: [
            ("Meet me where the water ends", "Juno Reyes", LyricLine.Part.lead),
            ("I'll be there before the light", "Ada Mirren", .lead),
            ("(before the light)", "Ada Mirren", .background),
            ("Bring the map we never read", "Juno Reyes", .lead),
            ("Leave the rest of it behind", "Ada Mirren", .lead),
            ("Two moons over Ohio", "Juno Reyes", .lead),
        ].enumerated().map { index, line in
            LyricLine(
                id: index, start: Double(index) * 4, end: Double(index) * 4 + 3, text: line.0, part: line.2,
                singer: line.1)
        })
}
#endif
