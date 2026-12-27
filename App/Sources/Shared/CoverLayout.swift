import SwiftUI

/// How a page of covers is laid out: as rows, or as covers side by side in one of three sizes. Each page remembers
/// its own choice.
enum CoverLayout: String, CaseIterable {
    case list, large, medium, small

    /// Where a page keeps its choice.
    static let albumsKey = "library.albums.view"
    static let jumpBackInKey = "home.jumpBackIn.view"
    static let artistsKey = "library.artists.view"
    static let playlistsKey = "library.playlists.view"
    static let mixesKey = "home.madeForYou.view"
    static let releasesKey = "forYou.releases.view"

    /// What the button offers. The largest text leaves room for two covers across at most, which medium is then.
    static func choices(isAccessibilitySize: Bool) -> [CoverLayout] {
        isAccessibilitySize ? [.list, .large, .medium] : allCases
    }

    /// The choice as it can be drawn, for one made at another text size.
    func drawn(isAccessibilitySize: Bool) -> CoverLayout {
        isAccessibilitySize && self == .small ? .medium : self
    }

    /// Two, three or four across an upright phone, and as many of about the same size as fit a wider screen.
    func columnCount(width: CGFloat, isAccessibilitySize: Bool) -> Int {
        let fewest: Int
        let narrowest: CGFloat
        switch self {
        case .list: return 1
        case .large: (fewest, narrowest) = isAccessibilitySize ? (1, 280) : (2, 168)
        case .medium: (fewest, narrowest) = isAccessibilitySize ? (2, 150) : (3, 140)
        case .small: (fewest, narrowest) = isAccessibilitySize ? (2, 150) : (4, 100)
        }
        return max(fewest, Int((max(0, width) + columnSpacing) / (narrowest + columnSpacing)))
    }

    func columns(width: CGFloat, isAccessibilitySize: Bool) -> [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: columnSpacing, alignment: .topLeading),
            count: columnCount(width: width, isAccessibilitySize: isAccessibilitySize))
    }

    /// How many covers or rows stand in for a page that loads: about a screen of them.
    func placeholderCount(width: CGFloat, isAccessibilitySize: Bool) -> Int {
        let rows =
            switch self {
            case .list: 10
            case .large: 3
            case .medium: 4
            case .small: 5
            }
        return rows * columnCount(width: width, isAccessibilitySize: isAccessibilitySize)
    }

    /// Between two covers side by side.
    var columnSpacing: CGFloat {
        switch self {
        case .list, .large: 16
        case .medium: 12
        case .small: 8
        }
    }

    /// Between a tile's last line of text and the cover under it. Rows bring their own room.
    var rowSpacing: CGFloat {
        switch self {
        case .list: 0
        case .large: 20
        case .medium: 18
        case .small: 14
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .large: "square.grid.2x2.fill"
        case .medium: "square.grid.3x3.fill"
        case .small: "square.grid.4x3.fill"
        }
    }

    /// By size and not by number, which depends on the screen.
    var title: String {
        switch self {
        case .list: String(localized: "List", comment: "How a page of covers is laid out.")
        case .large: String(localized: "Large covers", comment: "How a page of covers is laid out.")
        case .medium: String(localized: "Medium covers", comment: "How a page of covers is laid out.")
        case .small: String(localized: "Small covers", comment: "How a page of covers is laid out.")
        }
    }
}
