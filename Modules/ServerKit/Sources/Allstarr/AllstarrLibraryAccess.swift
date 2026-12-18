import Foundation
import SongbirdModels

// These operations remain on the Jellyfin-compatible Allstarr layer until its separate API migration.
protocol AllstarrLibraryAccess: Sendable {
    func similarAlbumPicks(to albumId: String, limit: Int) async throws -> [AllstarrSimilarAlbum]
    func homeJumpBackIn(history: [AllstarrPlay]?, mixes: [AllstarrMix]) async throws -> [JumpBackInItem]
    func homeRecentPlays(history: [AllstarrPlay]?) async throws -> [RecentPlay]
    func homeListeningHistory(_ history: AllstarrHistory, service: AllstarrService?) async -> HomeSectionResults
}

extension JellyfinLibrary: AllstarrLibraryAccess {}

extension MusicLibraryBrowsing {
    /// Loads the existing Allstarr recommendations when this backend has the compatible service layer.
    public func similarAlbumPicks(to albumId: String, limit: Int = 12) async throws -> [AllstarrSimilarAlbum] {
        guard let library = self as? any AllstarrLibraryAccess else { return [] }
        return try await library.similarAlbumPicks(to: albumId, limit: limit)
    }
}

extension MusicLibraryHome {
    /// Applies an existing Allstarr collection-history override when the compatible layer is available.
    public func homeJumpBackIn(history: [AllstarrPlay]?, mixes: [AllstarrMix] = []) async throws -> [JumpBackInItem] {
        guard let library = self as? any AllstarrLibraryAccess else { return try await homeJumpBackIn() }
        return try await library.homeJumpBackIn(history: history, mixes: mixes)
    }

    /// Loads native collection history while retaining the existing mix-context argument.
    public func homeJumpBackIn(mixes: [AllstarrMix]) async throws -> [JumpBackInItem] {
        try await homeJumpBackIn(history: nil, mixes: mixes)
    }

    /// Applies an existing Allstarr song-history override when the compatible layer is available.
    public func homeRecentPlays(history: [AllstarrPlay]?) async throws -> [RecentPlay] {
        guard let library = self as? any AllstarrLibraryAccess else { return try await homeRecentPlays() }
        return try await library.homeRecentPlays(history: history)
    }

    /// Uses the existing Allstarr history adapter, falling back to native shelves for other backends.
    public func homeListeningHistory(
        _ history: AllstarrHistory, service: AllstarrService? = nil
    ) async -> HomeSectionResults {
        if let library = self as? any AllstarrLibraryAccess {
            return await library.homeListeningHistory(history, service: service)
        }
        async let jump: [JumpBackInItem]? = capabilities.jumpBackIn ? try? await homeJumpBackIn() : nil
        async let recent: [RecentPlay]? = capabilities.recentPlays ? try? await homeRecentPlays() : nil
        return await HomeSectionResults(madeForYou: nil, jumpBackIn: jump, recentlyPlayed: recent)
    }
}
