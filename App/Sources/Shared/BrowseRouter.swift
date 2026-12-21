import Observation
import ServerKit
import SongbirdModels
import SwiftUI

/// One tab's navigation path. Each tab owns one and puts it in the environment, so code that
/// isn't a NavigationLink (a context menu's "Go to Artist", a button in a sheet) can push a page.
@MainActor
@Observable
final class BrowseRouter {
    // Layout changes insert or remove the sidebar root ahead of its detail pages.
    var path: [AnyHashable] = []

    /// The library album a service's album was picked from, by the service album's id, so that page keeps the
    /// same source menu and can switch back.
    @ObservationIgnored var albumOrigins: [String: AlbumSourceOrigin] = [:]
    /// Library albums to open with only the library's own songs, picked on a service's page.
    @ObservationIgnored var opensLibraryOnly: Set<String> = []

    /// Pushes a page by value: AlbumSummary, ArtistSummary, PlaylistSummary, Mix or Decade.
    func show(_ value: some Hashable) {
        path.append(AnyHashable(value))
    }

    /// Swaps the page on top for another, as when an album's versions menu opens a different edition: Back still
    /// leads where it led before.
    func replaceTop(with value: some Hashable) {
        if path.isEmpty { path.append(AnyHashable(value)) } else { path[path.count - 1] = AnyHashable(value) }
    }
}

/// Where a service's album page came from: the library album, its sources and its own number of songs.
struct AlbumSourceOrigin {
    let summary: AlbumSummary
    let twins: AllstarrAlbumTwins
    let librarySongCount: Int?
}
