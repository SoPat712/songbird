import CoreGraphics

/// The buttons the player's bar in a wide window has room for beside Previous, Play and Next, the cover and the title,
/// which always stay. A button is there at its full size or not at all, and the title gets whatever they leave.
struct PlayerBarPieces: Equatable, Sendable {
    /// Lyrics and Up Next, the last to go.
    var pages = true
    /// The song's menu, which has the star in it too.
    var menu = true
    var star = true
    /// Shuffle and Repeat, the first to go: Up Next has them as well.
    var modes = true

    static let widest: CGFloat = 760
    static let height: CGFloat = 64
    /// The least the page shows at both ends of the bar.
    static let margin: CGFloat = 16
    static let button: CGFloat = 44
    /// Play's room. Its ring and the double arrows are wider than the other symbols: with a button's room each, they
    /// nearly touched while Shuffle and Repeat stood apart.
    static let play: CGFloat = 58
    /// Every symbol beside the title and beside Play is drawn alike, whether it switches something or opens a page.
    static let symbol: CGFloat = 19
    /// Behind Shuffle and Repeat while they are on.
    static let disc: CGFloat = 36
    static let cover: CGFloat = 46
    /// Around Play: how much of the song has played.
    static let ring: CGFloat = 38
    static let ringWidth: CGFloat = 2.5
    /// Before the cover, and between it and the title.
    static let gap: CGFloat = 12
    /// Between the title and the buttons after it.
    static let titleEnd: CGFloat = 8
    /// From the bar's round ends to the room of the first and the last button, whose glyphs stand further in.
    static let end: CGFloat = 12
    /// About as much of a title as says which song it is, at the standard text size.
    static let narrowestTitle: CGFloat = 150

    /// The same for larger text, up to the largest size the bar writes in.
    static func narrowestTitle(textScale: CGFloat) -> CGFloat { narrowestTitle * min(1.4, max(1, textScale)) }

    static let all = PlayerBarPieces()

    /// The bar's width on a page with `room` between its edges.
    static func barWidth(in room: CGFloat) -> CGFloat { min(widest, max(0, room - 2 * margin)) }

    /// What a bar of this width leaves its title.
    func titleWidth(in room: CGFloat) -> CGFloat {
        let after = CGFloat((pages ? 2 : 0) + (menu ? 1 : 0) + (star ? 1 : 0))
        let buttons = 2 + (modes ? 2 : 0) + after
        return Self.barWidth(in: room) - 2 * Self.end - Self.cover - 2 * Self.gap - Self.titleEnd
            - Self.play - buttons * Self.button
    }
}

extension PlayerBarPieces {
    /// Takes buttons away in their order until the title has `narrowestTitle`.
    init(room: CGFloat, narrowestTitle: CGFloat = Self.narrowestTitle) {
        self.init()
        let steps: [WritableKeyPath<PlayerBarPieces, Bool>] = [\.modes, \.star, \.menu, \.pages]
        for step in steps where titleWidth(in: room) < narrowestTitle { self[keyPath: step] = false }
    }
}
