import SwiftUI

/// What a page's top buttons and status bar stand on while its header scrolls away under them: a part of the header's
/// picture, the foot where the picture has faded into a plain color, or the page itself. Each can be light or dark for
/// itself. Buttons made for a dark photo were gray circles with white signs once white page was under them.
enum HeaderUnderBar: Equatable {
    /// Which eighth of the picture, counted from its top.
    case picture(eighth: Int)
    case foot, page

    /// How far the middle of the buttons is above the end of the bar, where a page's safe area begins.
    static let buttonsAboveBarEnd: CGFloat = 32

    /// - Parameters:
    ///   - scrolled: How far the page has scrolled; 0 at rest.
    ///   - topInset: The page's top safe area: the status bar and the bar of buttons.
    ///   - height: The header's height from the screen's top edge.
    ///   - pictureEnds: Where in the header, from 0 to 1, more of the plain color shows than of the picture.
    ///   - pictureTop: How far below the header's top edge the picture begins.
    ///   - pictureHeight: How high the whole picture is drawn; as high as the header when nil.
    init(
        scrolled: CGFloat, topInset: CGFloat, height: CGFloat, pictureEnds: CGFloat, pictureTop: CGFloat = 0,
        pictureHeight: CGFloat? = nil
    ) {
        let buttons = scrolled + topInset - Self.buttonsAboveBarEnd
        if buttons >= height {
            self = .page
        } else if buttons >= height * pictureEnds {
            self = .foot
        } else {
            // A page pulled down draws its picture larger, with about the same part of it under the buttons as at rest.
            let place = max(scrolled, 0) + topInset - Self.buttonsAboveBarEnd - pictureTop
            self = .picture(eighth: min(7, max(0, Int(place / max(1, pictureHeight ?? height) * 8))))
        }
    }
}
