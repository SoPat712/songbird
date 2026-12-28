import CoreGraphics
import Foundation
import Observation

/// Where the field behind Now Playing is, and the card in front of it that stands for the coming song. The card
/// shows its song's field through itself (`AmbientWindow`), and when that song starts the field grows out of the
/// card.
@MainActor
@Observable
public final class AmbientPlace {
    public static let shared = AmbientPlace()

    public struct Card: Equatable, Sendable {
        /// Whose card it is (the queue entry), so a card that goes away clears only its own word.
        public var id: UUID
        public var artworkURL: URL?
        /// On screen, in global points.
        public var frame: CGRect

        public init(id: UUID, artworkURL: URL?, frame: CGRect) {
            self.id = id
            self.artworkURL = artworkURL
            self.frame = frame
        }
    }

    /// The page a card is on. Up Next and the lyrics each have one for the same coming song, and Up Next is often laid
    /// out behind the lyrics: when both kept their place in one spot, the one nobody saw took the other's away.
    public enum Page: Sendable {
        case upNext
        case lyrics
    }

    private struct Stand {
        var card: Card?
        var last: (card: Card, leftAt: TimeInterval)?
        var frameNow: (@MainActor () -> CGRect?)?
    }

    /// They aren't observed: a card reports its frame on every frame it moves, and each of those used to redraw the whole
    /// field behind Now Playing.
    @ObservationIgnored private var stands: [Page: Stand] = [:]
    /// The song the listener has just gone back from, whose field returns to its card.
    @ObservationIgnored var returningSong: UUID?

    /// Says where a page's card for the coming song is, or that it has none any more.
    public func setCard(_ card: Card?, on page: Page) {
        var stand = stands[page] ?? Stand()
        if let old = stand.card, old.id != card?.id { stand.last = (old, ProcessInfo.processInfo.systemUptime) }
        stand.card = card
        stands[page] = stand
    }

    /// Takes a page's card away, unless it stands for another song by now.
    public func removeCard(of song: UUID, on page: Page) {
        if stands[page]?.card?.id == song { setCard(nil, on: page) }
    }

    /// Where a page's card is this instant, from the list that scrolls it: the frame it reported is from when it was last
    /// laid out.
    public func followCard(on page: Page, _ frameNow: @escaping @MainActor () -> CGRect?) {
        stands[page, default: Stand()].frameNow = frameNow
    }

    /// The page's card that stands for this song, or stood for it until a moment ago: when the song starts, the card has
    /// often turned to the one after it already.
    func card(for song: UUID, on page: Page) -> Card? {
        guard let stand = stands[page] else { return nil }
        if let card = stand.card, card.id == song { return card }
        guard let last = stand.last, last.card.id == song, ProcessInfo.processInfo.systemUptime - last.leftAt < 1 else {
            return nil
        }
        return last.card
    }

    /// The page's card, or the last one there was: behind the queue's last song there is none, and the one that comes
    /// when the listener goes back from it stands where that one stood.
    func newestCard(on page: Page) -> Card? { stands[page].flatMap { $0.card ?? $0.last?.card } }

    /// Where that card is on screen now.
    func frame(of card: Card, on page: Page) -> CGRect { stands[page]?.frameNow?() ?? card.frame }

    /// Whether the listener has just gone back from this song, so that its field is on its way into its card.
    public func isReturning(_ song: UUID) -> Bool { returningSong == song }

    /// The field on screen, in global points.
    public internal(set) var fieldFrame = CGRect.zero
    /// Whether that field moves right now. The card in front of it stands still with it.
    public internal(set) var fieldIsMoving = false
    /// Whether that field answers the beat, so that the card's clouds grow and shine with the page's.
    public internal(set) var fieldAnswersBeat = false
    /// Whether that field shows its cover's colors, or has begun to fade to them. Before, it is one plain color.
    public internal(set) var fieldHasItsColors = false
    /// How that field is shaded, and where its words are.
    var dimming = 0.10
    var legibilityRegion = CGRect(x: 0, y: 0.14, width: 1, height: 0.86)

    public init() {}
}
