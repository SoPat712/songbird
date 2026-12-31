import CoreGraphics

/// The cover at the head of a page: a square, or an artist's round photo.
enum DetailCoverShape {
    case square, round

    /// The gap between the bar's buttons and the cover. A circle is narrow at its top and stands a little between them.
    var topMargin: CGFloat { self == .square ? 4 : -12 }

    /// Its side on an upright phone: 256 of 402 points for a cover. A circle that wide looked larger than any cover, so
    /// a photo is smaller.
    func side(pageWidth: CGFloat) -> CGFloat {
        switch self {
        case .square: min(300, max(200, pageWidth * 0.637)).rounded()
        case .round: min(240, max(160, pageWidth * 0.512)).rounded()
        }
    }

    /// Whether the cover has scrolled out of the page and under the bar, which then shows it small with the name and
    /// Play. Until then the bar has only its buttons, on the cover's ground.
    /// - Parameters:
    ///   - scrolled: How far the page has scrolled; 0 at rest, below 0 pulled down.
    ///   - isSideways: On a phone's side the cover has one size (`PhoneLandscapeHeader`).
    func hasLeft(scrolled: CGFloat, pageWidth: CGFloat, isSideways: Bool) -> Bool {
        let end = isSideways ? Self.sidewaysMargin + Self.sidewaysSide : topMargin + side(pageWidth: pageWidth)
        return scrolled >= end
    }

    static let sidewaysSide: CGFloat = 180
    static let sidewaysMargin: CGFloat = 20
}
