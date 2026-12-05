import PlaybackEngine
import SongbirdModels
import Foundation

/// Resolves server audio without exposing a backend's authentication or seek parameters.
public protocol MusicStreamResolving: StreamResolving {
    /// Resolves audio starting at a finite, nonnegative offset in seconds when transcoding.
    /// Original files retain their full timeline so the player can seek locally.
    func source(for track: PlayableTrack, startOffset: TimeInterval) async throws -> StreamSource
}

public extension MusicStreamResolving {
    /// Resolves audio from the beginning using the engine's shared stream contract.
    func source(for track: PlayableTrack) async throws -> StreamSource {
        try await source(for: track, startOffset: 0)
    }
}
