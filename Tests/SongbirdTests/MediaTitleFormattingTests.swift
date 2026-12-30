import Foundation
import SongbirdModels
import Testing

struct MediaTitleFormattingTests {
    @Test(arguments: [nil, "", "<Unknown>", " \t\n"] as [String?])
    func missingTitlesUseLocalizedMediaNames(title: String?) {
        #expect(MediaTitleFormatting.album(title) == String(localized: "Unknown album"))
        #expect(MediaTitleFormatting.artist(title) == String(localized: "Unknown artist"))
        #expect(MediaTitleFormatting.song(title) == String(localized: "Unknown song"))
        // A line naming the album beside other facts leaves a missing one out.
        #expect(MediaTitleFormatting.knownAlbum(title) == nil)
        #expect(MediaTitleFormatting.genre(title) == String(localized: "Unknown genre"))
        #expect(MediaTitleFormatting.knownGenre(title) == nil)
    }

    @Test(arguments: [
        ("afrobeat", "Afrobeat"), ("hip hop", "Hip Hop"), ("contemporary r&b", "Contemporary R&B"), ("k-pop", "K-Pop"),
        ("edm", "EDM"), ("aor", "AOR"), ("uk garage", "UK Garage"), ("nwobhm", "NWOBHM"), ("dusk", "Dusk"),
        ("drum and bass", "Drum and Bass"),
        ("R&B", "R&B"), ("EDM", "EDM"), ("Synth-pop", "Synth-pop"),
    ])
    func genresInLowercaseGetTheirCapitals(name: String, shown: String) {
        #expect(MediaTitleFormatting.capitalizedGenre(name) == shown)
    }

    @Test func aShownGenreHasItsCapitalsAndIsLeftOutWhenItSaysNothing() {
        #expect(MediaTitleFormatting.shownGenre("indie folk") == "Indie Folk")
        #expect(MediaTitleFormatting.shownGenre(" Hip-Hop ") == "Hip-Hop")
        #expect(MediaTitleFormatting.shownGenre("<Unknown>") == nil)
        #expect(MediaTitleFormatting.shownGenre("  ") == nil)
        #expect(MediaTitleFormatting.shownGenre(nil) == nil)
    }

    @Test(arguments: ["Paper Moons", "Juno Reyes", "Two Moons Over Ohio", "夜の歌", "  A title  "])
    func validTitlesKeepTheOriginalText(title: String) {
        #expect(MediaTitleFormatting.album(title) == title)
        #expect(MediaTitleFormatting.knownAlbum(title) == title)
        #expect(MediaTitleFormatting.artist(title) == title)
        #expect(MediaTitleFormatting.song(title) == title)
    }

    @Test(arguments: ["Unknown", "<unknown>", "<UNKNOWN>", "The <Unknown> Song", " <Unknown> "])
    func onlyTheExactServerPlaceholderIsReplaced(title: String) {
        #expect(MediaTitleFormatting.album(title) == title)
        #expect(MediaTitleFormatting.artist(title) == title)
        #expect(MediaTitleFormatting.song(title) == title)
    }
}
