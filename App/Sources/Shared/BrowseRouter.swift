import Observation
import SwiftUI

/// One tab's navigation path. Each tab owns one and puts it in the environment, so code that
/// isn't a NavigationLink (a context menu's "Go to Artist", a button in a sheet) can push a page.
@MainActor
@Observable
final class BrowseRouter {
    // Layout changes insert or remove the sidebar root ahead of its detail pages.
    var path: [AnyHashable] = []

    /// Pushes a page by value: AlbumSummary, ArtistSummary, PlaylistSummary, Mix or Decade.
    func show(_ value: some Hashable) {
        path.append(AnyHashable(value))
    }
}
