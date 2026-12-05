import SwiftUI

/// The gaps of every grid of album covers, and of the placeholder that stands in for one while it loads.
/// Before 2026-11-30 the Albums page and Library used 16 and 20, the artist's albums and
/// a decade 14 and 18, and the placeholder 14 and 18, so the Albums page's covers moved as they arrived.
enum AlbumGrid {
    /// Between two covers side by side.
    static let columnSpacing: CGFloat = 16
    /// Between a tile's last line of text and the cover under it.
    static let rowSpacing: CGFloat = 20
}

/// The cover sizes of a shelf that scrolls sideways: one for every ordinary
/// shelf and one for a shelf that leads its page. Shelves used 110, 120, 132, 140 and 150 before 2026-11-30.
enum ShelfCover {
    static let regular: CGFloat = 120
    /// The daily mixes at the top of For You.
    static let featured: CGFloat = 150
    /// An artist's round picture in a shelf (Search's Artists, the Listening pages).
    static let artist: CGFloat = 96
}
