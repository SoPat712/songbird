import AVFAudio
import AudioToolbox
import Foundation
import Synchronization

#if DEBUG
import SongbirdModels
#endif

/// Decodes a server transcode without a content length or byte ranges.
///
/// Opening, reading and seeking may wait for the network. Call them from a decoding thread,
/// never the main thread or an audio render callback.
public final class ProgressiveDecoder: PCMSource, LoadingReporting {
    /// A failure while opening, downloading or decoding the stream.
    public enum Failure: Error, Equatable {
        /// The starting time or frame cannot be represented in the stream's timeline.
        case invalidPosition
        /// The stream URL cannot be constructed.
        case invalidURL
        /// The server rejected the request.
        case httpStatus(Int)
        /// The server said no source can play the song, and that waiting won't change it.
        case unplayable
        /// The stream ended without producing audio.
        case noAudio
        /// The stream did not become ready before the opening deadline.
        case timedOut
        /// The decoder was closed.
        case cancelled
        /// The iPhone has no room for the audio that arrives.
        case storageFull
        /// Core Audio could not open the stream parser.
        case open(OSStatus)
        /// Core Audio could not read a supported audio format.
        case property(OSStatus)
        /// Core Audio could not parse the received bytes.
        case parse(OSStatus)
        /// The audio converter failed.
        case decode(String)
        /// The download failed.
        case network(String)
    }

    /// Float32, non-interleaved PCM at the stream's sample rate and channel count.
    public var processingFormat: AVAudioFormat { stream.processingFormat }
    /// Server transcodes have no known playable length.
    public var knownLengthInFrames: AVAudioFramePosition? { nil }
    /// Frames returned so far, including the requested starting offset.
    public var position: AVAudioFramePosition { stream.position }

    private let stream: ProgressiveStream
    private let lease: UInt64

    var receivedByteCount: Int64 { stream.receivedByteCount }

    /// A kept download's stored stretches; otherwise only the downloaded audio ahead of playback.
    public var loadedAudio: LoadedAudio? { stream.loadedAudio }

    /// Opens a progressive download, allowing 20 seconds for external songs and 15 for other songs to start.
    public convenience init(
        url: URL, headers: [String: String], container: String, startTime: TimeInterval,
        validateURL: (@Sendable (URL) throws -> Void)? = nil
    ) throws {
        try self.init(
            url: url, headers: headers, container: container, startTime: startTime,
            configuration: .default,
            timeout: StreamCache.currentPlaybackContext?.startupTimeout
                ?? (StreamDiagnostics.songID(from: url).hasPrefix("ext-") ? 20 : 15),
            validateURL: validateURL
        )
    }

    /// With `keepsDownload`, the whole transcode downloads into a file in `directory` as fast as the
    /// server sends it, and seeks inside what's there play from that file. A song opened part
    /// way through then downloads its start too. A decoder reopened on the same thread for the same
    /// address, as after a superseded seek, shares that download.
    ///
    /// An original opened from its start can `adopt` the download a `StreamCache` already has running
    /// for it, so the song needs no second request; a later start time opens its own request instead.
    init(
        url: URL,
        headers: [String: String],
        container: String,
        startTime: TimeInterval,
        configuration: URLSessionConfiguration,
        timeout: TimeInterval,
        validateURL: (@Sendable (URL) throws -> Void)? = nil,
        expectedDuration: TimeInterval? = nil,
        reconnectPolicy: StreamReconnectPolicy = StreamReconnectPolicy(),
        clock: StreamClock = .live,
        keepsDownload: Bool = false,
        directory: URL = FileManager.default.temporaryDirectory,
        adopting cache: StreamCache? = nil,
        networkChanges: StreamNetworkChangeRegistry = StreamNetworkChange.registry,
        conversion: ProgressiveConversion = .live
    ) throws {
        let validateURL = validateURL ?? StreamCache.currentTransportValidation ?? StreamCache.validateTransportURL
        try validateURL(url)
        let shared = keepsDownload ? ProgressiveStream.shared(for: url) : nil
        let stream =
            shared
            ?? ProgressiveStream(
                url: url, headers: headers, container: container, configuration: configuration,
                timeout: timeout, validateURL: validateURL,
                expectedDuration: expectedDuration ?? StreamCache.currentPlaybackContext?.duration,
                songID: StreamCache.currentPlaybackContext?.songID ?? StreamDiagnostics.songID(from: url),
                reconnectPolicy: reconnectPolicy, clock: clock, keepsDownload: keepsDownload, directory: directory,
                networkChanges: networkChanges, conversion: conversion
            )
        let lease = stream.attach()
        self.stream = stream
        self.lease = lease
        if keepsDownload { ProgressiveStream.share(stream, for: url) }
        EngineCancellation.current?.register { [weak stream] in stream?.interrupt(lease) }
        do {
            try EngineCancellation.current?.checkCancellation()
            try stream.open(at: startTime, lease: lease, adopting: cache)
        } catch {
            if keepsDownload, error as? Failure == .cancelled || error is CancellationError {
                ProgressiveStream.keepForReopening(stream, for: url)
            }
            stream.detach(lease)
            throw error
        }
    }

    deinit { stream.detach(lease) }

    /// Whether a kept download of this address is open on this thread, for a decoder reopened after
    /// a superseded seek to take over.
    static func sharesDownload(for url: URL) -> Bool {
        ProgressiveStream.shared(for: url) != nil
    }

    /// Waits through reconnects for up to `maxFrames`, returning nil only at the end of the song.
    public func read(maxFrames: AVAudioFrameCount = 8192) throws -> AVAudioPCMBuffer? {
        try stream.read(maxFrames: maxFrames, lease: lease)
    }

    /// Plays a kept download from this frame when it's there; otherwise cancels the download and
    /// opens another transcode at this frame in the track's timeline.
    public func seek(to frame: AVAudioFramePosition) throws {
        try stream.seek(to: frame, lease: lease)
    }
}
