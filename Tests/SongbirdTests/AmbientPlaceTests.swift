import CoreGraphics
import Foundation
import Testing

/// The field behind Now Playing lets a song's colors grow out of the card that stood for it: that card has to be found,
/// and where the listener sees it.
@MainActor
struct AmbientPlaceTests {
    private let song = UUID()
    private let following = UUID()
    private let overLyrics = CGRect(x: 126, y: 164, width: 262, height: 58)
    private let inUpNext = CGRect(x: 18, y: 258, width: 366, height: 88)

    private func card(_ song: UUID, _ frame: CGRect) -> AmbientPlace.Card {
        AmbientPlace.Card(id: song, artworkURL: nil, frame: frame)
    }

    /// Up Next is often laid out behind the lyrics, with a card for the same song.
    @Test func aCardNobodySeesLeavesTheOneInFrontAlone() throws {
        let place = AmbientPlace()
        place.followCard(on: .upNext) { CGRect(x: 0, y: 2_000, width: 366, height: 88) }
        place.setCard(card(song, overLyrics), on: .lyrics)
        place.setCard(card(song, inUpNext), on: .upNext)
        var found = try #require(place.card(for: song, on: .lyrics))
        #expect(place.frame(of: found, on: .lyrics) == overLyrics)

        place.removeCard(of: song, on: .upNext)
        found = try #require(place.card(for: song, on: .lyrics))
        #expect(place.frame(of: found, on: .lyrics) == overLyrics)
    }

    @Test func aCardThatHasJustTurnedIsFoundForBothSongs() {
        let place = AmbientPlace()
        place.setCard(card(song, inUpNext), on: .upNext)
        place.setCard(card(following, inUpNext), on: .upNext)
        #expect(place.card(for: song, on: .upNext)?.frame == inUpNext)
        #expect(place.card(for: following, on: .upNext)?.frame == inUpNext)
        #expect(place.card(for: UUID(), on: .upNext) == nil)
        #expect(place.card(for: song, on: .lyrics) == nil)
    }

    /// Going back from the queue's last song: its card is gone, and the one that comes stands where it stood.
    @Test func aCardThatIsGoneStillSaysWhereItStood() {
        let place = AmbientPlace()
        #expect(place.newestCard(on: .upNext) == nil)
        place.setCard(card(song, inUpNext), on: .upNext)
        // Only its own word: the card for the song after may have come before this one went.
        place.removeCard(of: following, on: .upNext)
        #expect(place.newestCard(on: .upNext)?.id == song)
        place.removeCard(of: song, on: .upNext)
        #expect(place.newestCard(on: .upNext)?.frame == inUpNext)
    }

    @Test func theListSaysWhereItHasScrolledItsCard() throws {
        let place = AmbientPlace()
        let scrolled = inUpNext.offsetBy(dx: 0, dy: -120)
        place.setCard(card(song, inUpNext), on: .upNext)
        place.followCard(on: .upNext) { scrolled }
        let found = try #require(place.card(for: song, on: .upNext))
        #expect(place.frame(of: found, on: .upNext) == scrolled)
        // A list that isn't on screen doesn't know.
        place.followCard(on: .upNext) { nil }
        #expect(place.frame(of: found, on: .upNext) == inUpNext)
    }
}
