import SwiftUI

/// The gaps of every grid of album covers, and of the placeholder that stands in for one while it loads:
/// a placeholder with gaps of its own makes the covers move as they arrive.
enum AlbumGrid {
    /// Between two covers side by side.
    static let columnSpacing: CGFloat = 16
    /// Between a tile's last line of text and the cover under it.
    static let rowSpacing: CGFloat = 20
}

/// The cover sizes of a shelf that scrolls sideways: one for every ordinary
/// shelf and one for a shelf that leads its page.
enum ShelfCover {
    case regular
    /// The daily mixes at the top of For You.
    case featured
    /// An artist's round picture in a shelf (Search's Artists, the Listening pages).
    case artist

    /// The cover's side, which is also the width its title has. Accessibility text needs more of it: a single word
    /// ("Electronic") was wider than the usual tile and broke in the middle.
    func side(at size: DynamicTypeSize) -> CGFloat {
        let sides: (usual: CGFloat, large: CGFloat, largest: CGFloat) =
            switch self {
            case .regular: (120, 160, 220)
            case .featured: (150, 180, 260)
            case .artist: (96, 140, 200)
            }
        return size >= .accessibility4 ? sides.largest : size.isAccessibilitySize ? sides.large : sides.usual
    }
}

/// The tiles of a shelf that scrolls sideways. A lazy row is as tall as the tiles it has built, and at accessibility
/// sizes names take as many lines as they need: a longer one further along ran into the heading below. There every
/// tile is laid out at once.
struct ShelfStack<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: spacing) { content }
        } else {
            LazyHStack(alignment: .top, spacing: spacing) { content }
        }
    }
}

extension View {
    /// Keeps a shelf as tall as its tiles. A view that scrolls sideways takes any height it is offered, so two of
    /// them on a page could share its height evenly: one got a gap under it and the other cut its covers off.
    func shelfHeight() -> some View {
        fixedSize(horizontal: false, vertical: true)
    }
}
