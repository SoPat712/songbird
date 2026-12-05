import SongbirdModels

/// Supplies album loudness metadata that was absent from a song's playback context.
public protocol AlbumGainResolving: Sendable {
    /// Returns the album's correction in dB, or nil when the album has no gain metadata.
    func albumGain(for track: PlayableTrack) async throws -> Float?
}
