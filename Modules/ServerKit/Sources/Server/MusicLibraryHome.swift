import Foundation
import SongbirdModels

/// Optional listening shelves. A Subsonic backend returns empty arrays for unsupported shelves and
/// advertises them as unavailable in its capabilities; unavailable sections in aggregate results are nil.
public protocol MusicLibraryHome: Sendable {
    /// Optional features available to Home and its widgets.
    var capabilities: MusicServerCapabilities { get }
    /// Loads Home shelves independently, retaining successful sections.
    func homeSections(now: Date) async -> HomeSectionResults
    /// Loads all supported Home shelves.
    func home(now: Date) async throws -> HomeFeed
    /// Loads generated listening mixes, when supported.
    func homeMixes(now: Date) async throws -> [Mix]
    /// Loads recently played collections and artists, when supported.
    func homeJumpBackIn() async throws -> [JumpBackInItem]
    /// Loads recent songs, when supported.
    func homeRecentPlays() async throws -> [RecentPlay]
    /// Loads the server's own album lists, when supported.
    func homeAlbums() async throws -> HomeAlbums
    /// Loads the listening shelves used in widget snapshots.
    func widgetRecentSections() async throws -> (jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay])
}

extension MusicLibraryHome {
    /// Loads Home shelves for the current time.
    public func homeSections() async -> HomeSectionResults {
        await homeSections(now: .now)
    }

    /// Loads supported shelves independently and omits unsupported ones.
    public func homeSections(now: Date) async -> HomeSectionResults {
        async let mixes: [Mix]? = capabilities.mixes ? try? await homeMixes(now: now) : nil
        async let jump: [JumpBackInItem]? = capabilities.jumpBackIn ? try? await homeJumpBackIn() : nil
        async let recent: [RecentPlay]? = capabilities.recentPlays ? try? await homeRecentPlays() : nil
        return await HomeSectionResults(madeForYou: mixes, jumpBackIn: jump, recentlyPlayed: recent)
    }

    /// Loads Home for the current time.
    public func home() async throws -> HomeFeed {
        try await home(now: .now)
    }

    /// Loads supported shelves, leaving unsupported ones empty.
    public func home(now: Date) async throws -> HomeFeed {
        async let mixes: [Mix] = capabilities.mixes ? try await homeMixes(now: now) : []
        async let jump: [JumpBackInItem] = capabilities.jumpBackIn ? try await homeJumpBackIn() : []
        async let recent: [RecentPlay] = capabilities.recentPlays ? try await homeRecentPlays() : []
        return try await HomeFeed(madeForYou: mixes, jumpBackIn: jump, recentlyPlayed: recent)
    }

    /// Loads mixes for the current time.
    public func homeMixes() async throws -> [Mix] {
        try await homeMixes(now: .now)
    }

    /// An unsupported mixes shelf has no items.
    public func homeMixes(now: Date) async throws -> [Mix] { [] }

    /// An unsupported collection-history shelf has no items.
    public func homeJumpBackIn() async throws -> [JumpBackInItem] { [] }

    /// An unsupported recent-songs shelf has no items.
    public func homeRecentPlays() async throws -> [RecentPlay] { [] }

    /// Unsupported album lists have no items.
    public func homeAlbums() async throws -> HomeAlbums { HomeAlbums() }

    /// Loads supported widget shelves without requiring every server to offer both.
    public func widgetRecentSections() async throws -> (jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay]) {
        async let jump: [JumpBackInItem] = capabilities.jumpBackIn ? try await homeJumpBackIn() : []
        async let recent: [RecentPlay] = capabilities.recentPlays ? try await homeRecentPlays() : []
        return try await (jump, recent)
    }
}
