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

    /// The album whose page is on top, however it was opened.
    var shownAlbumID: String? {
        switch path.last?.base {
        case let album as AlbumSummary: album.id
        case let page as AlbumAtService: page.album.id
        case let found as SearchDetailDestination:
            if case .album(let album) = found.hit { album.id } else { nil }
        default: nil
        }
    }

    /// Pushes a page by value: AlbumSummary, ArtistSummary, PlaylistSummary, Mix or Decade.
    func show(_ value: some Hashable) {
        path.append(AnyHashable(value))
    }

    /// Pushes a page unless it is the one on top already: an artist's song opened from the artist's page leads back to
    /// that page, not to a second copy of it.
    func showUnlessOnTop(_ page: AnyHashable) {
        if let top = path.last, let id = Self.pageID(page), Self.pageID(top) == id { return }
        path.append(page)
    }

    private static func pageID(_ page: AnyHashable) -> String? {
        switch page.base {
        case let artist as ArtistSummary: "artist \(artist.id)"
        case let album as AlbumSummary: "album \(album.id)"
        case let playlist as PlaylistSummary: "playlist \(playlist.id)"
        case let found as SearchDetailDestination:
            switch found.hit {
            case .artist(let artist): "artist \(artist.id)"
            case .album(let album): "album \(album.id)"
            default: nil
            }
        default: nil
        }
    }

    /// Swaps the page on top for another, as when an album's versions menu opens a different edition: Back still
    /// leads where it led before.
    func replaceTop(with value: some Hashable) {
        if path.isEmpty { path.append(AnyHashable(value)) } else { path[path.count - 1] = AnyHashable(value) }
    }
}
