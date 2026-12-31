import CoreGraphics
import Foundation
import SongbirdModels
import Testing

/// The head of the pages about an album, a playlist, a mix, a genre, a decade and an artist.
struct DetailHeaderTests {
    /// A phone 402 points wide, where the drawing has a cover of 256.
    @Test func theCoverIsAboutTwoThirdsOfThePage() {
        #expect(DetailCoverShape.square.side(pageWidth: 402) == 256)
        #expect(DetailCoverShape.round.side(pageWidth: 402) == 206)
        // A small phone's stays large enough to look at, and a large one's leaves room for the songs.
        #expect(DetailCoverShape.square.side(pageWidth: 300) == 200)
        #expect(DetailCoverShape.square.side(pageWidth: 600) == 300)
        #expect(DetailCoverShape.round.side(pageWidth: 300) == 160)
        #expect(DetailCoverShape.round.side(pageWidth: 600) == 240)
    }

    private func hasLeft(_ shape: DetailCoverShape, _ scrolled: CGFloat, isSideways: Bool = false) -> Bool {
        shape.hasLeft(scrolled: scrolled, pageWidth: isSideways ? 874 : 402, isSideways: isSideways)
    }

    @Test func theBarShowsTheNameOnceTheWholeCoverIsUnderIt() {
        #expect(!hasLeft(.square, 0))
        #expect(!hasLeft(.square, 130))
        #expect(!hasLeft(.square, 259))
        #expect(hasLeft(.square, 260))
        #expect(hasLeft(.square, 5_000))
        // An artist's photo is smaller and leaves sooner.
        #expect(!hasLeft(.round, 193))
        #expect(hasLeft(.round, 194))
    }

    @Test func aPagePulledDownStillShowsItsCover() {
        #expect(!hasLeft(.square, -300))
    }

    @Test func onAPhonesSideTheCoverHasOneSize() {
        #expect(!hasLeft(.square, 199, isSideways: true))
        #expect(hasLeft(.square, 200, isSideways: true))
        #expect(hasLeft(.round, 200, isSideways: true))
    }

    @Test func anAlbumsFactsLeaveOutWhatIsNotKnown() {
        #expect(
            AlbumFormatting.facts(genres: ["indie folk"], year: 2026, duration: 2_460) == "Indie Folk · 2026 · 41 min")
        #expect(AlbumFormatting.facts(genres: [], year: 2026, duration: 2_460) == "2026 · 41 min")
        #expect(AlbumFormatting.facts(genres: ["Rock"], year: nil, duration: nil) == "Rock")
        #expect(AlbumFormatting.facts(genres: [], year: 1999, duration: 0) == "1999")
        #expect(AlbumFormatting.facts(genres: [], year: nil, duration: nil).isEmpty)
    }

    /// With allstarr some of the album's songs are on services, and the length isn't known until all are.
    @Test func anAlbumsFactsKeepTheirOrderWithoutALength() {
        #expect(AlbumFormatting.facts(genres: ["Jazz", "Soul"], year: 1965, duration: nil) == "Jazz · 1965")
    }

    @Test func anArtistWithoutAPhotoHasUpToFourOfTheirCovers() {
        func covers(_ names: [String]) -> [String] {
            let albums = names.enumerated().map { index, name in
                AlbumSummary(
                    id: "\(index)", title: name, artist: "A", artworkURL: URL(string: "https://example.com/\(name)"))
            }
            return ArtistFormatting.photoCovers(of: albums).map(\.lastPathComponent)
        }
        #expect(covers(["one", "two", "one", "three", "four", "five"]) == ["one", "two", "three", "four"])
        #expect(covers(["one", "one"]) == ["one"])
        #expect(covers([]).isEmpty)
    }
}
