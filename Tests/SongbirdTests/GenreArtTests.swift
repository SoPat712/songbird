import Foundation
import Testing

struct GenreArtTests {
    private var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func first(_ genre: String) -> GenreInstrument? { GenreArt.instruments(for: genre).first }

    private static func picks(
        from names: [String], using generator: inout some RandomNumberGenerator
    ) -> [LibraryGenre] {
        GenreArt.picks(from: GenreArt.tiles(for: names), count: 8, using: &generator)
    }

    @Test func bigGenresHaveAnInstrumentOfTheirOwn() {
        #expect(first("Rock") == .electricGuitar)
        #expect(first("Electronic") == .synthesizer)
        #expect(first("Hip-Hop") == .boombox)
        #expect(first("Jazz") == .saxophone)
        #expect(first("Pop") == .stageMicrophone)
        #expect(first("R&B") == .studioMicrophone)
        #expect(first("Folk") == .banjo)
        #expect(first("Classical") == .violin)
        #expect(first("Blues") == .harmonica)
        #expect(first("Latin") == .maracas)
    }

    @Test(arguments: [
        ("hip hop", "Hip-Hop"), ("Hip-Hop/Rap", "Rap"), ("Contemporary R&B", "R&B"), ("Rhythm and Blues", "R&B"),
        ("Drum & Bass", "Drum and Bass"), ("Rock & Roll", "Rock"), ("Música Mexicana", "musica mexicana"),
        ("lo-fi", "Lofi"), ("Merseybeat", "Rock"),
    ])
    func spellingsOfAGenreGetTheSameInstrument(spelling: String, genre: String) {
        #expect(first(spelling) != nil)
        #expect(first(spelling) == first(genre))
    }

    @Test func theLastWordSaysWhatTheMusicIs() {
        #expect(first("Country Rock") == .electricGuitar)
        #expect(first("Jazz Rap") == .boombox)
        #expect(first("Folk Metal") == .starBass)
        #expect(first("Christian Rock") == .electricGuitar)
    }

    @Test func theMusicOfAPlaceKeepsItsInstruments() {
        #expect(first("Latin Pop") == .maracas)
        #expect(first("Indian Classical") == .sitar)
        #expect(first("Celtic Rock") == .harp)
        // A style from Korea or Japan that sounds like pop is pop.
        #expect(first("K-Pop") == .stageMicrophone)
        #expect(first("J-Pop") == .stageMicrophone)
    }

    @Test func wordsAreNotFoundInsideOtherWords() {
        #expect(first("Score") == .horn)
        #expect(first("UK Garage") == .sampler)
        #expect(first("Garage Rock") == .electricGuitar)
        #expect(first("Synthwave") == .synthesizer)
        #expect(first("Metalcore") == .starBass)
        #expect(first("Frenchcore") == .drumMachine)
    }

    @Test(arguments: ["Other", "Miscellaneous", "Favorites", "", "12345", "Рок"])
    func aNameThatSaysNothingGetsACover(name: String) {
        #expect(first(name) == nil)
        #expect(GenreArt.looks(for: [name]).first?.instrument == nil)
    }

    @Test func aPageOfTilesHasNoPictureOrColorTwice() {
        for seed in 1...200 {
            var generator = SamplingGenerator(seed: UInt64(seed))
            let picked = Self.picks(from: Self.library, using: &generator)
            let looks = picked.map(\.look)
            #expect(Set(picked).count == 8)
            #expect(Set(looks.compactMap(\.instrument)).count == 8)
            #expect(Set(looks.map(\.color)).count == 8)
        }
    }

    @Test func aGenreThatSaysNothingGetsNoTile() {
        var generator = SamplingGenerator(seed: 3)
        #expect(Self.picks(from: ["<Unknown>", "Folk"], using: &generator).map(\.name) == ["Folk"])
    }

    @Test func thePageIsDrawnAtRandom() {
        let draws = (1...20).map { seed -> [String] in
            var generator = SamplingGenerator(seed: UInt64(seed))
            return Self.picks(from: Self.library, using: &generator).map(\.name)
        }
        #expect(Set(draws).count > 1)
    }

    @Test func mostOfThePageIsGenresEveryoneKnows() {
        var generator = SamplingGenerator(seed: 4)
        let niche = (1...300).map { "Regional Style \($0)" }
        let picked = Self.picks(from: ["Rock", "Jazz", "Folk", "Pop", "Blues", "Soul"] + niche, using: &generator)
        #expect(picked.filter { !$0.name.hasPrefix("Regional") }.count >= 5)
        #expect(picked.count == 8)
    }

    @Test func aTagThatListsSeveralGenresOnlyFillsAGap() {
        var generator = SamplingGenerator(seed: 2)
        let list = "Rap, US Rap, Alternative"
        for _ in 0..<50 {
            #expect(!Self.picks(from: Self.library + [list], using: &generator).contains { $0.name == list })
        }
        #expect(Set(Self.picks(from: ["Rock", list], using: &generator).map(\.name)) == ["Rock", list])
    }

    @Test func aLibraryOfOneKindOfMusicStillFillsThePage() {
        var generator = SamplingGenerator(seed: 9)
        let rock = ["Hard", "Punk", "Art", "Glam", "Surf", "Soft", "Garage", "Classic", "Space"].map { "\($0) Rock" }
        let picked = Self.picks(from: rock, using: &generator)
        #expect(Set(picked).count == 8)
        #expect(Set(picked.map(\.look.color)).count == 8)
        #expect(Self.picks(from: ["Rock"], using: &generator).map(\.name) == ["Rock"])
        #expect(Self.picks(from: [], using: &generator).isEmpty)
    }

    /// The tile a listener remembers from Search is the one they look for among all genres.
    @Test func searchShowsAGenreAsTheGenresPageDoes() {
        let names = Self.library + ["hip hop", "HIP-HOP"]
        let listed = GenreArt.tiles(for: names)
        #expect(Set(listed.map { $0.title.lowercased() }).count == listed.count)
        #expect(GenreArt.count(of: names) == listed.count)
        for seed in 1...50 {
            var generator = SamplingGenerator(seed: UInt64(seed))
            #expect(GenreArt.picks(from: listed, count: 8, using: &generator).allSatisfy(listed.contains))
        }
    }

    @Test func tilesNextToEachOtherDifferInTheWholeList() {
        let looks = GenreArt.looks(for: Self.library.sorted())
        for index in looks.indices {
            for distance in [1, 2, 4] where index >= distance {
                #expect(looks[index].color != looks[index - distance].color)
                if let instrument = looks[index].instrument {
                    #expect(instrument != looks[index - distance].instrument)
                }
            }
        }
    }

    @Test func aGenreLooksTheSameOnEveryLaunch() {
        #expect(GenreArt.looks(for: ["Other"]) == [GenreTileLook(instrument: nil, color: .plum)])
        #expect(GenreArt.looks(for: ["Rock"]) == [GenreTileLook(instrument: .electricGuitar, color: .red)])
    }

    @Test(arguments: GenreInstrument.allCases)
    func everyInstrumentHasItsPicture(instrument: GenreInstrument) {
        let picture = root.appending(
            path:
                "App/Resources/Assets.xcassets/Instruments/\(instrument.rawValue).imageset/\(instrument.rawValue).heic")
        #expect(FileManager.default.fileExists(atPath: picture.path), "\(instrument.rawValue) has no picture")
        #expect(instrument.colors.count == 2)
    }

    @Test(arguments: BrowseTileColor.allCases)
    func whiteTextIsReadableOnEveryColor(color: BrowseTileColor) {
        func contrast(_ rgb: UInt32) -> Double {
            let parts = [16, 8, 0].map { shift -> Double in
                let part = Double(rgb >> UInt32(shift) & 0xFF) / 255
                return part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
            }
            return 1.05 / (0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2] + 0.05)
        }
        #expect(contrast(color.start) >= 5.2)
        #expect(contrast(color.end) >= 3)
    }

    private static let library = [
        "Rock", "Pop", "Jazz", "Classical", "Electronic", "Hip-Hop", "R&B", "Soul", "Funk", "Folk", "Country", "Blues",
        "Latin", "Reggae", "Metal", "Punk", "Indie", "Alternative", "Soundtrack", "Ambient", "House", "Techno", "Disco",
        "Gospel", "Bollywood", "Celtic", "Bluegrass", "Salsa", "Tango", "Trance", "Dubstep", "Hard Rock", "Art Pop",
        "Baroque", "Opera", "Drill", "Grunge", "Lo-Fi", "Trip-Hop", "Ska", "Afrobeats", "Children's Music", "Christmas",
        "Comedy", "New Age", "Swing", "Synthpop", "Other", "World", "Zydeco",
    ]
}
