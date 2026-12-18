import AVFAudio
import Foundation
import Synchronization

/// Opens a source on a song's decoding thread, or synchronously during offline rendering.
public struct PCMSourceFactory: Sendable {
    /// Opens audio at a position in the original song's timeline, in seconds.
    public var open: @Sendable (StreamSource, _ startTime: TimeInterval) throws -> any PCMSource

    /// Creates a factory, including factories backed by memory for offline rendering.
    public init(open: @escaping @Sendable (StreamSource, _ startTime: TimeInterval) throws -> any PCMSource) {
        self.open = open
    }

    /// Uses sparse files for seekable originals and progressive decoding for streams of unknown length,
    /// with transcodes kept whole in a file.
    /// The app's streams share one session (`StreamSessions.live`), so a song can start on a connection left open.
    /// `-SongbirdDebugOwnSessions` gives each stream its own, as before 2026-12-02, so one build can be timed both ways.
    public static let live = PCMSourceFactory { stream, startTime in
        try openNetworkSource(
            stream, startTime: startTime, configuration: .default,
            sessions: StreamSessions.sharesConnections ? .live : nil
        )
    }

    private static let progressiveFiles = Mutex<Set<URL>>([])

    static func openNetworkSource(
        _ stream: StreamSource, startTime: TimeInterval, configuration: URLSessionConfiguration,
        sessions: StreamSessions? = nil, directory: URL = FileManager.default.temporaryDirectory
    ) throws -> any PCMSource {
        func progressive(
            url: URL, headers: [String: String], container: String, keepsDownload: Bool = false,
            adopting cache: StreamCache? = nil
        ) throws -> ProgressiveDecoder {
            try ProgressiveDecoder(
                url: url, headers: headers, container: container, startTime: startTime,
                configuration: configuration,
                timeout: StreamCache.currentPlaybackContext?.startupTimeout
                    ?? StreamPlaybackContext(songID: StreamDiagnostics.songID(from: url), duration: nil).startupTimeout,
                keepsDownload: keepsDownload, directory: directory, adopting: cache
            )
        }

        switch stream {
        case .file(let url, let headers, let container):
            let songID = StreamCache.currentPlaybackContext?.songID ?? StreamDiagnostics.songID(from: url)
            // A reader reopened after a seek cut a read short takes over this song's running download,
            // so a seek into what's already here needs no request.
            if ProgressiveDecoder.sharesDownload(for: url) {
                return try progressive(url: url, headers: headers, container: container ?? "", keepsDownload: true)
            }
            if let shared = StreamCache.shared(for: url) {
                EngineCancellation.current?.register { shared.cancellationFired() }
                shared.attachUser()
                defer { shared.detachUser() }
                let decoder = try SeekableFileSource(cache: shared, container: container)
                if startTime > 0 {
                    try decoder.seek(
                        to: AVAudioFramePosition((startTime * decoder.processingFormat.sampleRate).rounded()))
                }
                return CachedPCMSource(decoder: decoder, cache: shared)
            }
            let cache = try StreamCache(
                url: url, headers: headers, directory: directory, configuration: configuration, sessions: sessions,
                reconnectPolicy: StreamReconnectPolicy()
            )
            EngineCancellation.current?.register { cache.cancellationFired() }
            // A file of unknown length decodes as it arrives, downloading whole into a file so seeks
            // inside what's there play from the phone. From its start it carries on with the
            // download already running, so the song makes one request; a later start replaces that
            // download with one from there.
            func progressiveFile() throws -> ProgressiveDecoder {
                progressiveFiles.withLock { _ = $0.insert(url) }
                StreamDiagnostics.recordRoute(
                    songID: songID, route: "progressive", reason: "unknown length, playing progressively"
                )
                return try progressive(
                    url: url, headers: headers, container: container ?? "", keepsDownload: true, adopting: cache
                )
            }
            do {
                try EngineCancellation.current?.checkCancellation()
                cache.start()
                guard try cache.lengthFromResponse() != nil else {
                    return try progressiveFile()
                }
                // Seeks FLAC and MP3 by jumping to the right frame instead of downloading up to it.
                let decoder = try SeekableFileSource(cache: cache, container: container)
                guard decoder.lengthInFrames > 0 else {
                    return try progressiveFile()
                }
                if startTime > 0 {
                    try decoder.seek(
                        to: AVAudioFramePosition((startTime * decoder.processingFormat.sampleRate).rounded()))
                }
                let switchedBack = progressiveFiles.withLock { $0.remove(url) != nil }
                StreamDiagnostics.recordRoute(
                    songID: songID, route: "ranges", reason: switchedBack ? "switched back to ranges" : "known length"
                )
                let source = CachedPCMSource(decoder: decoder, cache: cache)
                cache.share()
                return source
            } catch {
                // A progressive decoder that took the download over, and kept it for the decoder a
                // seek reopens, ends it itself.
                if !cache.isInUse { cache.cancel() }
                throw error
            }
        case .transcode(let url, let headers, let container):
            StreamDiagnostics.recordRoute(
                songID: StreamCache.currentPlaybackContext?.songID ?? StreamDiagnostics.songID(from: url),
                route: "transcode", reason: "server transcode"
            )
            // The whole transcode downloads into a file, so seeks and dead zones play from the phone.
            return try progressive(url: url, headers: headers, container: container, keepsDownload: true)
        }
    }
}

private final class CachedPCMSource: PCMSource, LoadingReporting {
    let decoder: SeekableFileSource
    let cache: StreamCache

    init(decoder: SeekableFileSource, cache: StreamCache) {
        self.decoder = decoder
        self.cache = cache
        cache.attachUser()
    }

    // The download closes with its last reader; one reopened on this thread may have taken it over.
    deinit { cache.detachUser() }

    /// The downloaded bytes, mapped to the song's time in proportion.
    var loadedAudio: LoadedAudio? {
        let seconds = Double(decoder.lengthInFrames) / decoder.processingFormat.sampleRate
        guard seconds.isFinite, seconds > 0 else { return nil }
        let loaded = cache.loadedFractions
        return LoadedAudio(
            ranges: loaded.ranges.map { ($0.lowerBound * seconds)...($0.upperBound * seconds) },
            isComplete: loaded.isComplete
        )
    }

    var processingFormat: AVAudioFormat { decoder.processingFormat }
    var knownLengthInFrames: AVAudioFramePosition? { decoder.knownLengthInFrames }
    var position: AVAudioFramePosition { decoder.position }

    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        try decoder.read(maxFrames: maxFrames)
    }

    func seek(to frame: AVAudioFramePosition) throws {
        try decoder.seek(to: frame)
    }
}

// `lock` guards cancellation and its handlers. The current token is installed only on its decoding thread.
final class EngineCancellation: @unchecked Sendable {
    private static let threadKey = "PlaybackEngine.sourceCancellation"
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [@Sendable () -> Void] = []

    static var current: EngineCancellation? {
        Thread.current.threadDictionary[threadKey] as? EngineCancellation
    }

    func withCurrent<T>(_ body: () throws -> T) rethrows -> T {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[Self.threadKey]
        dictionary[Self.threadKey] = self
        defer {
            if let previous {
                dictionary[Self.threadKey] = previous
            } else {
                dictionary.removeObject(forKey: Self.threadKey)
            }
        }
        return try body()
    }

    func register(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        let runNow = cancelled
        if !runNow { handlers.append(handler) }
        lock.unlock()
        if runNow { handler() }
    }

    func checkCancellation() throws {
        lock.lock()
        let stopped = cancelled
        lock.unlock()
        if stopped { throw CancellationError() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let callbacks = handlers
        handlers.removeAll()
        lock.unlock()
        for callback in callbacks { callback() }
    }
}
