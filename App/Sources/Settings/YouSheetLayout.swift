import Foundation
import SongbirdModels

/// The small connection line on the You sheet's account card.
enum AccountConnectionStatus: Equatable {
    case checking, online, offlineMode, unreachable

    /// Offline mode wins: Songbird stops checking the server while it's on.
    init(offlineMode: Bool, reachability: ServerReachability) {
        if offlineMode {
            self = .offlineMode
            return
        }
        switch reachability {
        case .reachable: self = .online
        case .unreachable: self = .unreachable
        case .unknown, .checking: self = .checking
        }
    }

    /// The server is rechecked every 30 seconds; the card keeps the last result meanwhile instead of flickering.
    static func shownReachability(_ phase: ServerReachability, previous: ServerReachability) -> ServerReachability {
        phase == .checking ? previous : phase
    }

    var title: String {
        switch self {
        case .checking:
            String(localized: "Checking…", comment: "Account connection status while the server is checked.")
        case .online: String(localized: "Online", comment: "Account connection status.")
        case .offlineMode: String(localized: "Offline mode", comment: "Account connection status.")
        case .unreachable: String(localized: "Can't reach server", comment: "Account connection status.")
        }
    }
}

/// Which account-dependent rows the You sheet shows; plain Jellyfin must look complete without them.
struct YouSheetSections: Equatable {
    /// allstarr's own section: Your listening, Your taste, Following and Library requests, then Scrobbling, which
    /// allstarr does on the server.
    let showsYourMusic: Bool
    let showsFollowing: Bool
    /// The streaming songs and albums this listener added to the library or asked for.
    let showsLibraryRequests: Bool
    /// The listener's stats and Recap.
    let showsListening: Bool
    /// The listener's taste and sound.
    let showsTaste: Bool
    /// Plain Jellyfin scrobbles from the app, so its Scrobbling row stays with Playback.
    let showsScrobblingInPlayback: Bool

    init(
        isAllstarr: Bool, supportsReleases: Bool, supportsLibraryAdditions: Bool = false,
        supportsStats: Bool = false, supportsTaste: Bool = false
    ) {
        showsYourMusic = isAllstarr
        showsFollowing = isAllstarr && supportsReleases
        showsLibraryRequests = isAllstarr && supportsLibraryAdditions
        showsListening = isAllstarr && supportsStats
        showsTaste = isAllstarr && supportsTaste
        showsScrobblingInPlayback = !isAllstarr
    }
}
