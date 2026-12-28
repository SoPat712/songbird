import Foundation

/// The car screen's tabs, in the phone's order; For You only with allstarr.
public enum CarPlayTab: String, CaseIterable, Sendable {
    case home, library, forYou, search
}

/// What the car screen needs to know about the listener's account to choose its tabs and content.
public struct CarPlayAccountState: Equatable, Sendable {
    /// The current account, nil when signed out.
    public var accountID: UUID?
    /// The account offers personal mixes or followed releases.
    public var supportsForYou: Bool
    /// Showing music on this iPhone instead of the server's.
    public var isOffline: Bool

    public init(accountID: UUID?, supportsForYou: Bool, isOffline: Bool) {
        self.accountID = accountID
        self.supportsForYou = supportsForYou
        self.isOffline = isOffline
    }

    public var isSignedIn: Bool { accountID != nil }
}

/// A Home section on the car screen. Online it's the phone's Home with the things played last on top, where a tap
/// away counts most; offline, the phone's offline Home.
public enum CarPlayHomeSection: Equatable, Sendable {
    case madeForYou, recentlyPlayed, recentlyAdded, mostPlayed, downloadedMixes, downloadedAlbums
}

/// How many rows each Home section has, and whether Home is still loading or failed.
public struct CarPlayHomeContent: Equatable, Sendable {
    public var mixes: Int
    public var recentlyPlayed: Int
    public var recentlyAdded: Int
    public var mostPlayed: Int
    public var downloadedMixes: Int
    public var downloadedAlbums: Int
    public var isLoading: Bool
    public var hasError: Bool

    public init(
        mixes: Int = 0, recentlyPlayed: Int = 0, recentlyAdded: Int = 0, mostPlayed: Int = 0,
        downloadedMixes: Int = 0, downloadedAlbums: Int = 0, isLoading: Bool = false, hasError: Bool = false
    ) {
        self.mixes = mixes
        self.recentlyPlayed = recentlyPlayed
        self.recentlyAdded = recentlyAdded
        self.mostPlayed = mostPlayed
        self.downloadedMixes = downloadedMixes
        self.downloadedAlbums = downloadedAlbums
        self.isLoading = isLoading
        self.hasError = hasError
    }
}

/// Why a list has no rows, so it shows a message instead of a blank screen.
public enum CarPlayEmptyState: Equatable, Sendable {
    case loading, failed, nothingPlayed, nothingDownloaded, offline
}

/// The library pages, in the phone's order, then Favorites, which the phone keeps on Home.
public enum CarPlayLibraryCategory: String, CaseIterable, Sendable {
    case playlists, albums, artists, songs, downloaded, favorites
}

public enum CarPlayLayout {
    /// The tab bar's tabs, empty when signed out (the car shows the sign-in message instead).
    public static func tabs(for state: CarPlayAccountState, maximumTabCount: Int) -> [CarPlayTab] {
        guard state.isSignedIn else { return [] }
        let tabs = CarPlayTab.allCases.filter { $0 != .forYou || state.supportsForYou }
        return Array(tabs.prefix(max(1, maximumTabCount)))
    }

    /// The phone's rule for offline content: offline mode, or a finished server check that failed, for the
    /// account whose downloads are loaded.
    public static func isOffline(
        downloadsMatchAccount: Bool, offlineMode: Bool, isCheckingServer: Bool, downloadsAreOffline: Bool
    ) -> Bool {
        downloadsMatchAccount && (offlineMode || (!isCheckingServer && downloadsAreOffline))
    }

    /// Home's sections with rows, in order.
    public static func homeSections(_ content: CarPlayHomeContent, isOffline: Bool) -> [CarPlayHomeSection] {
        if isOffline {
            return [
                content.downloadedMixes > 0 ? .downloadedMixes : nil,
                content.downloadedAlbums > 0 ? .downloadedAlbums : nil,
            ].compactMap { $0 }
        }
        return [
            content.recentlyPlayed > 0 ? .recentlyPlayed : nil,
            content.mixes > 0 ? .madeForYou : nil,
            content.recentlyAdded > 0 ? .recentlyAdded : nil,
            content.mostPlayed > 0 ? .mostPlayed : nil,
        ].compactMap { $0 }
    }

    /// The message Home shows when it has no sections; nil while it has some.
    public static func homeEmptyState(_ content: CarPlayHomeContent, isOffline: Bool) -> CarPlayEmptyState? {
        guard homeSections(content, isOffline: isOffline).isEmpty else { return nil }
        if isOffline { return .nothingDownloaded }
        if content.isLoading { return .loading }
        return content.hasError ? .failed : .nothingPlayed
    }
}
