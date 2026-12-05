import Foundation
import SongbirdModels

/// Albums in the order of the artist each row shows, an artist's albums staying in the server's order.
enum AlbumArtistOrder {
    /// The most albums the phone loads whole to order them itself.
    static let limit = 5_000

    static func sorted(_ albums: [AlbumSummary]) -> [AlbumSummary] {
        albums.enumerated().map { (offset: $0.offset, album: $0.element, name: MediaTitleFormatting.artist($0.element.artist)) }
            .sorted { first, second in
                switch first.name.localizedStandardCompare(second.name) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: first.offset < second.offset
                }
            }
            .map(\.album)
    }
}
