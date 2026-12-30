import AVFAudio
import Foundation
import SongbirdModels

// Shared contract between the engine, the queue, the server layer and the app.
// Server-neutral: Jellyfin (and later OpenSubsonic) map their items into these types.
// `PlayableTrack` lives in SongbirdModels so library code can use it without the engine.

/// Where a song's audio comes from.
public enum StreamSource: Sendable, Hashable {
    /// The original file. Supports byte ranges, so seeking is instant and gapless is exact.
    case file(url: URL, headers: [String: String], container: String?)
    /// A server transcode. Length unknown and no byte ranges; it downloads whole into a file, and
    /// seeking past what's there re-requests the stream from that point, with the server's start parameter
    /// added to `url`'s query (Jellyfin `startTimeTicks`, seconds × 10,000,000; Subsonic `timeOffset` or
    /// OpenSubsonic `offset`, whole seconds).
    case transcode(url: URL, headers: [String: String], container: String)
}

/// Turns a track into a stream for the current quality setting and network.
public protocol StreamResolving: Sendable {
    func source(for track: PlayableTrack) async throws -> StreamSource
}

/// A resolver's or source's own error around the one that stopped the stream, so the engine can tell a dropped
/// connection from a song that can't be played.
public protocol StreamFailureWrapping: Error {
    var underlying: any Error { get }
}

/// A resolver whose songs can play from a copy on this iPhone (the song cache or a download) and
/// can give that copy up when it won't play, so the song streams instead.
public protocol LocalCopyDiscarding: StreamResolving {
    /// Whether the song is playing from such a copy, which a stream could replace.
    @MainActor func playsLocalCopy(of track: PlayableTrack) -> Bool
    /// Throws away the song's copy on this iPhone that just came back empty, short or unplayable;
    /// the next `source(for:)` for the song streams it.
    func discardLocalCopy(of track: PlayableTrack) async
    /// The source the listener chose for the playing song. The song plays on from the one it has until
    /// `chosenSourceSettled`, and no copy on this iPhone stands for the song any more.
    func chosenSource(for track: PlayableTrack) async throws -> StreamSource
    /// Whether the song goes on from the chosen source, or keeps the one it was playing from.
    @MainActor func chosenSourceSettled(for track: PlayableTrack, isTaken: Bool)
}

extension LocalCopyDiscarding {
    public func chosenSource(for track: PlayableTrack) async throws -> StreamSource {
        await discardLocalCopy(of: track)
        return try await source(for: track)
    }

    @MainActor public func chosenSourceSettled(for track: PlayableTrack, isTaken: Bool) {}
}

/// What became of the source a listener chose for the playing song. The song plays on from the one it has meanwhile.
public enum SourceChange: Sendable, Equatable {
    /// It is opening.
    case opening
    /// The song goes on from it.
    case changed
    /// It brought no audio, or not in time, and the song keeps the source it had.
    case failed
}

/// Decoded float PCM, pulled from a decoding thread (reads may block on the network).
public protocol PCMSource: AnyObject, Sendable {
    var processingFormat: AVAudioFormat { get }
    /// Exact playable length when known (files); nil for transcodes.
    var knownLengthInFrames: AVAudioFramePosition? { get }
    /// Next frame `read` returns, in the track's own timeline.
    var position: AVAudioFramePosition { get }
    /// Up to `maxFrames`; nil at the end.
    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer?
    func seek(to frame: AVAudioFramePosition) throws
}

extension StreamDecoder: PCMSource {
    /// A FLAC written while streaming declares no length (zero) and plays to its last frame.
    public var knownLengthInFrames: AVAudioFramePosition? { lengthInFrames > 0 ? lengthInFrames : nil }
}

/// The stretches of a song already on the phone, in seconds of its timeline, sorted and merged.
public struct LoadedAudio: Sendable, Equatable {
    public var ranges: [ClosedRange<TimeInterval>]
    /// The whole song, from its start to its end, is there.
    public var isComplete: Bool
    /// The first range starts where decoding has reached rather than where the audio does: everything
    /// between the playhead and it is already decoded and queued to play.
    public var startsAtDecoder: Bool

    public init(ranges: [ClosedRange<TimeInterval>] = [], isComplete: Bool = false, startsAtDecoder: Bool = false) {
        self.ranges = ranges
        self.isComplete = isComplete
        self.startsAtDecoder = startsAtDecoder
    }

    /// The ranges with the decoded, queued stretch after the playhead counted as loaded, so the scrubber
    /// doesn't show a gap just ahead of what's playing.
    public func ranges(fromPlayheadAt position: TimeInterval) -> [ClosedRange<TimeInterval>] {
        guard startsAtDecoder, position.isFinite, let first = ranges.first, position < first.lowerBound else {
            return ranges
        }
        return [position...first.upperBound] + ranges.dropFirst()
    }
}

/// A network source that can tell how much of its song has downloaded. Safe to read from any thread.
public protocol LoadingReporting: AnyObject, Sendable {
    /// Nil when the source can't tell.
    var loadedAudio: LoadedAudio? { get }
}

public enum PlaybackStatus: Sendable, Equatable {
    case idle
    /// Opening a stream or waiting for the first audio.
    case loading
    case playing
    case paused
    /// Playing was requested but the network hasn't delivered enough audio.
    case buffering
    case failed(String)
}

/// The retained level of each source; nil settings on the player disable karaoke.
public struct KaraokeSettings: Sendable, Hashable {
    /// Vocal level, from zero (removed) to one (original).
    public var vocals: Float
    /// Percussion level, from zero to one.
    public var drums: Float
    /// Bass level, from zero to one.
    public var bass: Float
    /// Remaining instruments' level, from zero to one.
    public var other: Float
    /// Guitar level, from zero to one; only a six-source model separates it (otherwise it stays in `other`).
    public var guitar: Float
    /// Piano level, from zero to one; only a six-source model separates it (otherwise it stays in `other`).
    public var piano: Float

    /// The most sources a model separates, in its order: drums, bass, other, vocals, guitar, piano.
    public static let sourceCount = 6

    /// Creates simple vocal control by leaving all instruments at their original levels.
    public init(
        vocals: Float = 1, drums: Float = 1, bass: Float = 1, other: Float = 1, guitar: Float = 1, piano: Float = 1
    ) {
        self.vocals = vocals
        self.drums = drums
        self.bass = bass
        self.other = other
        self.guitar = guitar
        self.piano = piano
    }

    var clampedForPlayback: Self {
        func clamp(_ value: Float) -> Float { value.isFinite ? min(1, max(0, value)) : 1 }
        return Self(
            vocals: clamp(vocals), drums: clamp(drums), bass: clamp(bass), other: clamp(other),
            guitar: clamp(guitar), piano: clamp(piano)
        )
    }

    /// Each source's cancellation gain, in the model's source order.
    var cancellationLevels: [Float] {
        let value = clampedForPlayback
        return [1 - value.drums, 1 - value.bass, 1 - value.other, 1 - value.vocals, 1 - value.guitar, 1 - value.piano]
    }
}

/// Settings → Playback.
public struct PlaybackSettings: Sendable, Hashable, Codable {
    /// 0 turns crossfade off and is the default; up to 12.
    public var crossfadeSeconds: Double = 0
    /// "Don't crossfade inside albums": consecutive songs of one album always play gapless.
    public var crossfadeInsideAlbums = false
    public var normalization: Normalization = .track
    public var equalizer: EqualizerSettings = .flat

    public init() {}

    public enum Normalization: String, Sendable, Hashable, Codable, CaseIterable {
        case off
        /// "By song"
        case track
        /// "By album"
        case album
    }
}

public struct EqualizerSettings: Sendable, Hashable, Codable {
    /// Band centers in Hz, as on the EQ screen.
    public static let frequencies: [Float] = [31, 62, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    /// Allowed gain per band and for the preamp, in dB.
    public static let gainRange: ClosedRange<Float> = -12...12

    public var preset: Preset
    /// One gain per frequency, in dB.
    public var bands: [Float]
    public var preamp: Float

    public init(preset: Preset, bands: [Float], preamp: Float) {
        self.preset = preset
        self.bands = bands
        self.preamp = preamp
    }

    public static let flat = EqualizerSettings(preset: .flat, bands: Array(repeating: 0, count: 10), preamp: 0)

    public enum Preset: String, Sendable, Hashable, Codable, CaseIterable {
        case flat, bassBoost, vocal, acoustic, lateNight, custom
    }
}
