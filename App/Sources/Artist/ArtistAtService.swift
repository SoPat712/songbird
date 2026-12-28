import ServerKit
import SongbirdModels
import SwiftUI

/// An artist at one of the places their music is: a streaming service, or the listener's own library. A tap on its name
/// under the artist's opens this page, which has only what is there.
struct ArtistAtService: Hashable {
    /// The artist by the id they have there.
    let artist: ArtistSummary
    let provider: AllstarrProvider
    /// The artist of the page it was opened from, who is the one the listener follows.
    let whole: ArtistSummary

    var isLibrary: Bool { !artist.id.hasPrefix("ext-") }

    /// The streaming service; nil for the library.
    var streamed: AllstarrProvider? { isLibrary ? nil : provider }

    /// The service as a search is limited to it; nil for the library, which the page's own list has in full.
    var service: AllstarrArtistPage.Service? {
        isLibrary ? nil : AllstarrArtistPage.Service(artistID: artist.id, source: provider.id)
    }

    /// The server adds what the artist's other services have to a list of albums, each under its own service's id.
    func holds(albumID id: String) -> Bool {
        guard let service = artist.id.range(of: "-artist-").map({ artist.id[..<$0.lowerBound] }), !isLibrary else {
            return Self.isInLibrary(id)
        }
        return id.hasPrefix("\(service)-album-")
    }

    func only(_ detail: ArtistDetail) -> ArtistDetail {
        var detail = detail
        detail.albums = detail.albums.filter { holds(albumID: $0.id) }
        detail.latestRelease = detail.albums.first
        // The server's own numbers are those of all the artist's services together.
        detail.summary.albumCount = detail.albums.count
        detail.summary.songCount = nil
        if isLibrary { detail.topSongs = detail.topSongs.filter { Self.isInLibrary($0.id) } }
        return detail
    }

    private static func isInLibrary(_ id: String) -> Bool { !["ext-", "alb_", "trk_"].contains(where: id.hasPrefix) }
}

/// An album opened from an artist's page at one service: that service's own version, or only the library's songs, where
/// the album opened by itself is every place's together.
struct AlbumAtService: Hashable {
    let album: AlbumSummary
}

extension EnvironmentValues {
    /// The page shows one service's albums, which open as that service has them.
    @Entry var opensAlbumsAtService = false
    /// The service whose songs the page lists, whose mark its streamed songs all carry.
    @Entry var pageService: AllstarrProvider?
}

extension AlbumSummary {
    /// What a tap on the album opens.
    func page(atService: Bool) -> AnyHashable {
        atService ? AnyHashable(AlbumAtService(album: self)) : AnyHashable(self)
    }
}
