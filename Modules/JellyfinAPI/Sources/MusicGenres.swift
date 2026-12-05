extension Client {
    /// Music genres across every library, for Siri's "play some jazz". Jellyfin deprecates /MusicGenres
    /// for /Genres, but /Genres lists music genres only when it's scoped to one music library. This module's
    /// warnings are off, so the generated call's deprecation stays here.
    public func musicGenres(_ input: Operations.GetMusicGenres.Input) async throws -> Operations.GetMusicGenres.Output {
        try await getMusicGenres(input)
    }
}
