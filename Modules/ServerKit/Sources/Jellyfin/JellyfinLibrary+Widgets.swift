import SongbirdModels

public extension JellyfinLibrary {
    /// Loads the two recent-collection shelves used by widgets, without generating Home's mixes.
    func widgetRecentSections() async throws -> (jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay]) {
        async let jump = homeJumpBackIn()
        async let recent = homeRecentPlays()
        return try await (jump, recent)
    }
}
