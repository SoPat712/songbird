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
    /// Loads the albums added last, when supported.
    func homeNewestAlbums() async throws -> [AlbumSummary]
    /// Loads the albums played most, when supported.
    func homeMostPlayedAlbums() async throws -> [AlbumSummary]
    /// Loads what the Play now cards can start. `known` is the answer before this one: a server that has to list all its
    /// albums for it isn't asked for them again while that answer holds.
    func homePlayNow(known: HomePlayNow?, now: Date) async throws -> HomePlayNow
    /// The songs of the Not heard lately card, the one played longest ago first.
    func songsNotHeardLately(_ found: HomePlayNow.NotHeard, now: Date) async throws -> [PlayableTrack]
    /// The songs of several albums, album after album in the order of `ids`.
    func albumSongs(ids: [String]) async throws -> [LibraryTrack]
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

    /// An unsupported list of new albums has no items.
    public func homeNewestAlbums() async throws -> [AlbumSummary] { [] }

    /// An unsupported list of most played albums has no items.
    public func homeMostPlayedAlbums() async throws -> [AlbumSummary] { [] }

    /// A server without an answer has no Play now cards of its own.
    public func homePlayNow(known: HomePlayNow?, now: Date) async throws -> HomePlayNow { HomePlayNow() }

    /// The songs that came with the card.
    public func songsNotHeardLately(_ found: HomePlayNow.NotHeard, now: Date) async throws -> [PlayableTrack] {
        found.songs
    }

    /// No songs, from a server that can't list them by album.
    public func albumSongs(ids: [String]) async throws -> [LibraryTrack] { [] }

    /// Loads supported widget shelves without requiring every server to offer both.
    public func widgetRecentSections() async throws -> (jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay]) {
        async let jump: [JumpBackInItem] = capabilities.jumpBackIn ? try await homeJumpBackIn() : []
        async let recent: [RecentPlay] = capabilities.recentPlays ? try await homeRecentPlays() : []
        return try await (jump, recent)
    }
}
