import AVFAudio
import AudioToolbox
import Foundation
import SongbirdModels
import Synchronization

// The decoding thread owns the threadDictionary binding; `state` guards data shared with URLSession.
private final class ProgressiveOffsetMemory: Sendable {
    struct State: Sendable {
        var fullFileLength: Int64?
        var ignoresStartTime = false
    }

    private static let threadKey = "PlaybackEngine.progressiveOffsets"
    private let url: URL
    private let state = Mutex(State())

    private init(url: URL) { self.url = url }

    static func current(for url: URL) -> ProgressiveOffsetMemory {
        let dictionary = Thread.current.threadDictionary
        if let memory = dictionary[threadKey] as? ProgressiveOffsetMemory, memory.url == url { return memory }
        let memory = ProgressiveOffsetMemory(url: url)
        dictionary[threadKey] = memory
        return memory
    }

    var snapshot: State { state.withLock { $0 } }

    func record(fullFileLength: Int64?, ignoresStartTime: Bool) {
        state.withLock {
            if let fullFileLength { $0.fullFileLength = fullFileLength }
            $0.ignoresStartTime = $0.ignoresStartTime || ignoresStartTime
        }
    }
}

/// A `StreamCache` download taken over by a progressive decoder; its identity tells its callbacks
/// apart from a later one's.
private final class CacheFeed: Sendable {
    let cache: StreamCache

    init(cache: StreamCache) { self.cache = cache }
}

// `condition` guards stream state, the parser and packet store. The decoding queue alone uses the
// converter and its retained inputs; its input callback locks `condition` only to take stored packets.
final class ProgressiveStream: NSObject, @unchecked Sendable, StreamNetworkChangeObserving {
    private typealias Failure = ProgressiveDecoder.Failure

    private struct PCMChunk {
        let buffer: AVAudioPCMBuffer
        var offset: Int
    }

    /// The packets of one response. Encoded frame `e`, counting the encoder's priming, plays at song
    /// frame `origin + e - primingFrames`.
    private struct Piece {
        let time: TimeInterval
        var frame: AVAudioFramePosition?
        /// The server sent the whole file from its start, so the audio before `time` is dropped.
        var discards: Bool
        var origin: AVAudioFramePosition = 0
        /// Where the piece joins the song; past `origin` when it discards.
        var startFrame: AVAudioFramePosition = 0
        var inputFormat: AVAudioFormat?
        var magicCookie: Data?
        var hasPacketTable = false
        var primingFrames = 0
        var remainderFrames = 0
        let firstRun: Int
        var endRun: Int
        var encodedFrames: AVAudioFramePosition = 0
        /// The response is over, by failing or by ending.
        var ended = false
        /// The response ended cleanly at the end of the song.
        var reachedEnd = false

        /// The song frame after the last stored packet, or the requested one before any format.
        var endFrame: AVAudioFramePosition? {
            guard inputFormat != nil else { return frame }
            return max(startFrame, origin + encodedFrames - AVAudioFramePosition(primingFrames))
        }

        /// The song frame where the audio ends, without the encoder's padding at the end of the song.
        var playableEnd: AVAudioFramePosition? {
            endFrame.map { reachedEnd ? $0 - AVAudioFramePosition(remainderFrames) : $0 }
        }

        var hasAudio: Bool {
            inputFormat != nil && encodedFrames - AVAudioFramePosition(primingFrames) > startFrame - origin
        }

        func holds(_ target: AVAudioFramePosition) -> Bool {
            guard endRun > firstRun, target >= origin, let end = endFrame else { return false }
            return target < end || reachedEnd
        }
    }

    /// A stretch set aside while a lead-in downloads: its packets and the pieces that fill them.
    private struct Stretch {
        let store: ProgressivePacketStore
        var pieces: [Piece]
    }

    /// A place in the song where converters give errors, until audio comes out again.
    private struct FailedConversion {
        /// Where the audio before it ends.
        let frame: AVAudioFramePosition
        /// How much of the song after it the next converter leaves out.
        var skipped: AVAudioFramePosition = 0
        var attempts = 0
    }

    private enum RequestKind {
        /// A new stretch of the song at a seek; buffered audio is dropped.
        case seek
        /// The same stretch continues where its download stopped.
        case reconnect
        /// A new stretch where decoding failed; buffered audio still plays.
        case recover
        /// The song from its start, while the stretch that began later is set aside and plays on.
        case leadIn
    }

    // The decoding thread owns this binding, so a source reopened there shares the download.
    // It also holds an interrupted opening until a replacement attaches or the thread ends.
    private static let sharedKey = "PlaybackEngine.progressiveDownload"

    private final class SharedDownload {
        let url: URL
        weak var stream: ProgressiveStream?
        var interruptedOpening: (stream: ProgressiveStream, lease: UInt64)?

        init(url: URL, stream: ProgressiveStream) {
            self.url = url
            self.stream = stream
        }

        deinit { releaseOpening() }

        func releaseOpening() {
            guard let opening = interruptedOpening else { return }
            interruptedOpening = nil
            opening.stream.detach(opening.lease)
        }
    }

    static func shared(for url: URL) -> ProgressiveStream? {
        guard let entry = Thread.current.threadDictionary[sharedKey] as? SharedDownload, entry.url == url,
            let stream = entry.stream, stream.isOpen
        else { return nil }
        return stream
    }

    static func share(_ stream: ProgressiveStream, for url: URL) {
        let dictionary = Thread.current.threadDictionary
        if let entry = dictionary[sharedKey] as? SharedDownload, entry.url == url, entry.stream === stream {
            // The replacement's lease is already attached before the opening gives up its own.
            entry.releaseOpening()
        } else {
            dictionary[sharedKey] = SharedDownload(url: url, stream: stream)
        }
    }

    // An interrupted initializer has no reader to keep the download alive until its replacement opens.
    static func keepForReopening(_ stream: ProgressiveStream, for url: URL) {
        guard let entry = Thread.current.threadDictionary[sharedKey] as? SharedDownload, entry.url == url,
            entry.stream === stream, entry.interruptedOpening == nil, stream.isOpen
        else { return }
        entry.interruptedOpening = (stream, stream.attach())
    }

    private let url: URL
    private let headers: [String: String]
    private let validateURL: @Sendable (URL) throws -> Void
    private let reconnectRequest: (@Sendable (URLRequest) throws -> URLRequest)?
    private let completion: (@Sendable (URL?) -> Void)?
    private let typeHint: AudioFileTypeID
    private let fileExtension: String
    private let ordinaryTimeout: TimeInterval
    private let standIn: StreamStandIn?
    private let expectedDuration: TimeInterval?
    private let songID: String
    private let offsetMemory: ProgressiveOffsetMemory
    private let keepsDownload: Bool
    private let directory: URL
    private let condition = NSCondition()
    private let reconnectQueue = DispatchQueue(label: "Playback progressive reconnect", qos: .utility)
    /// Replaced when a conversion on it never returns.
    private var decodingQueue = ProgressiveStream.makeDecodingQueue()
    private let conversion: ProgressiveConversion
    private let clock: StreamClock
    private let networkChanges: StreamNetworkChangeRegistry
    private let openedAt: TimeInterval

    // Guarded by `condition`.
    private var session: URLSession?
    private var task: URLSessionDataTask?
    // The download a `StreamCache` started, taken over in place of a request of our own.
    private var feed: CacheFeed?
    private var watchdog: DispatchSourceTimer?
    private var reconnectPolicy: StreamReconnectPolicy
    // Bytes of new audio since the last reconnect, toward refunding the reconnects.
    private var bytesSinceReconnect: Int64 = 0
    /// Half a minute at the smallest quality. An original file's limit (`StreamReconnectPolicy.refundBytes`) would be
    /// more than two minutes of it.
    private static let refundBytes: Int64 = 262_144
    private var reconnectPending = false
    private var reconnectID: UInt64 = 0
    private var reconnectDueAt: TimeInterval = 0
    private var openingDeadline: TimeInterval = 0
    private var lastDataAt: TimeInterval = 0
    private var lastReadAt: TimeInterval = 0
    private var activeReaders = 0
    private var requestCount = 0
    private var receivedBytes: Int64 = 0
    private var responseBytes: Int64 = 0
    // The running response's declared size; once that much is in, it's over even if left open.
    private var responseLength: Int64?
    private var responseStartedAt: TimeInterval?
    private var responseFailure: Failure?
    private var responseReason: String?
    /// The last error status the server answered a request with. A song that never started then failed on the
    /// server's side, not on a slow line, and says so (`startupFailure`).
    private var serverErrorStatus: Int?
    /// The words of an answer that is a message in place of the song, until it's over and says why.
    private var message: Data?
    private var fullFileLength: Int64?
    private var ignoresStartTime = false
    private var parser: AudioFileStreamID?
    private var downloadEnded = false
    /// Where a response ended cleanly short of the library's length, and the reconnect from there was sent.
    /// A transcode can come out a few seconds shorter than the length the library reports; the server then has
    /// nothing more to send from that point, and an empty answer there is the song's real end.
    private var shortEndTime: TimeInterval?
    private var headerBytes: Data?
    private var headerPiece: Int?
    private var leases: Set<UInt64> = []
    private var lastLease: UInt64 = 0
    private var activeLease: UInt64 = 0
    private var failure: Failure?
    private var downloadFailure: Failure?
    private var reportedFile = false
    private var reportedEnd = false
    // A finished file stays until the completion handler has linked it into the song cache.
    private var handingOver: URL?
    private var leftoverFile: URL?
    // One contiguous stretch of the song: the pieces that fill it and their packets.
    private var store: ProgressivePacketStore?
    private var pieces: [Piece] = []
    // A song opened part way through fetches its start once its stretch reaches the end. That stretch
    // is set aside here, and decoding reads whichever of the two holds the audio.
    private var spare: Stretch?
    private var decodesSpare = false
    // Decoding, which can trail the download by whole pieces.
    private var outputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var converterCookie: Data?
    private var converterInputs: ProgressiveConverterInputs?
    private var decodingScheduled = false
    /// Which run of `decodeStored` may act: one whose converter got stuck finds a later one in its place.
    private var decodingRun: UInt64 = 0
    private var stuckConversions = 0
    /// Where in the song the converter's audio ends.
    private var convertedTo: AVAudioFramePosition = 0
    private var conversionID: UInt64 = 0
    private var conversionDeadline: DispatchTime?
    /// What the running conversion gets on top if it can't be left behind at its deadline.
    private var conversionExtension: TimeInterval = 0
    private var failedConversion: FailedConversion?
    /// A stretch too long for silence that decoding has stopped at, until a seek.
    private var unreadable: UnreadableAudio?
    private var decodePiece = 0
    private var decodeRun = 0
    /// The packet of its first run a converter starts with.
    private var decodePacket = 0
    private var decodeFrom: AVAudioFramePosition?
    private var framesToSkip: AVAudioFramePosition = 0
    private var remainderFrames = 0
    private var converterEnded = false
    private var chunks: [PCMChunk] = []
    private var chunkHead = 0
    private var bufferedFrames = 0
    private var bufferLimit = 0
    private var hasAudio = false
    private var positionReady = false
    private var nextFrame: AVAudioFramePosition = 0
    private var generation: UInt64 = 0

    init(
        url: URL, headers: [String: String], container: String, configuration: URLSessionConfiguration,
        timeout: TimeInterval, validateURL: @escaping @Sendable (URL) throws -> Void,
        expectedDuration: TimeInterval?, songID: String, reconnectPolicy: StreamReconnectPolicy,
        clock: StreamClock, keepsDownload: Bool, directory: URL, networkChanges: StreamNetworkChangeRegistry,
        conversion: ProgressiveConversion
    ) {
        self.url = url
        self.headers = headers
        self.validateURL = validateURL
        reconnectRequest = StreamCache.currentReconnectRequest
        completion = StreamCache.currentCompletion
        ordinaryTimeout = timeout
        standIn = StreamCache.currentPlaybackContext?.standIn
        self.expectedDuration = expectedDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.songID = songID
        let offsetMemory = ProgressiveOffsetMemory.current(for: url)
        self.offsetMemory = offsetMemory
        let offsetState = offsetMemory.snapshot
        fullFileLength = offsetState.fullFileLength
        ignoresStartTime = offsetState.ignoresStartTime
        self.reconnectPolicy = reconnectPolicy
        self.clock = clock
        self.networkChanges = networkChanges
        self.conversion = conversion
        self.keepsDownload = keepsDownload
        self.directory = directory
        openedAt = clock.now()
        switch container.lowercased() {
        case "mp3": typeHint = kAudioFileMP3Type
        case "aac": typeHint = kAudioFileAAC_ADTSType
        case "m4a", "mp4": typeHint = kAudioFileM4AType
        case "flac": typeHint = kAudioFileFLACType
        default: typeHint = 0
        }
        // The extension lets Core Audio identify a finished file in the song cache.
        let name = String(
            container.lowercased().unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) })
        fileExtension = name.isEmpty ? "audio" : name
        super.init()
        clock.observeAdvances? { [weak self] in
            guard let self else { return }
            self.checkForStall()
            self.condition.lock()
            self.condition.broadcast()
            self.condition.unlock()
        }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration.gatedByOfflineMode(), delegate: self, delegateQueue: queue)
        networkChanges.register(self)
    }

    deinit { networkChanges.unregister(self) }

    var processingFormat: AVAudioFormat {
        condition.lock()
        defer { condition.unlock() }
        return outputFormat!
    }

    var position: AVAudioFramePosition {
        condition.lock()
        defer { condition.unlock() }
        return nextFrame
    }

    var receivedByteCount: Int64 {
        condition.lock()
        defer { condition.unlock() }
        return receivedBytes
    }

    var loadedAudio: LoadedAudio {
        condition.lock()
        defer { condition.unlock() }
        guard let outputFormat, failure != .cancelled else { return LoadedAudio() }
        var spans: [ClosedRange<AVAudioFramePosition>] = []
        if keepsDownload {
            for piece in pieces + (spare?.pieces ?? []) where piece.endRun > piece.firstRun {
                guard var end = piece.endFrame else { continue }
                // The song ends before the encoder's padding.
                if piece.reachedEnd { end -= AVAudioFramePosition(piece.remainderFrames) }
                if end > piece.origin { spans.append(piece.origin...end) }
            }
        } else if let end = pieces.last?.endFrame {
            // Packets are dropped once decoded, so only what's ahead of the decoder is still here; the player
            // counts the decoded stretch before it (`startsAtDecoder`).
            spans.append(nextFrame...max(nextFrame, end))
        }
        var merged: [ClosedRange<AVAudioFramePosition>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, span.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                merged.append(span)
            }
        }
        let rate = outputFormat.sampleRate
        let reachedEnd = pieces.last?.reachedEnd == true || spare?.pieces.last?.reachedEnd == true
        return LoadedAudio(
            ranges: merged.map { (Double($0.lowerBound) / rate)...(Double($0.upperBound) / rate) },
            isComplete: keepsDownload && merged.count == 1 && merged[0].lowerBound == 0 && reachedEnd,
            startsAtDecoder: !keepsDownload
        )
    }

    private var isOpen: Bool {
        condition.lock()
        defer { condition.unlock() }
        return failure != .cancelled
    }

    /// Makes a new decoder the one this stream serves; an earlier decoder's calls end as cancelled.
    func attach() -> UInt64 {
        condition.lock()
        defer { condition.unlock() }
        lastLease &+= 1
        leases.insert(lastLease)
        activeLease = lastLease
        condition.broadcast()
        return lastLease
    }

    /// Ends a decoder's waits. A kept download carries on for the decoder that replaces it.
    func interrupt(_ lease: UInt64) {
        guard keepsDownload else {
            cancel()
            return
        }
        condition.lock()
        defer { condition.unlock() }
        if activeLease == lease { activeLease = 0 }
        condition.broadcast()
    }

    /// Releases a decoder; the stream closes with its last one.
    func detach(_ lease: UInt64) {
        condition.lock()
        let removed = leases.remove(lease) != nil
        if activeLease == lease { activeLease = 0 }
        condition.broadcast()
        let unused = removed && leases.isEmpty
        condition.unlock()
        if unused { cancel() }
    }

    func open(at time: TimeInterval, lease: UInt64, adopting cache: StreamCache? = nil) throws {
        condition.lock()
        defer { condition.unlock() }
        try checkLease(lease)
        if let outputFormat {
            cache?.cancel()
            // A decoder reopened on a running download continues it from its own position.
            let frame = (time * outputFormat.sampleRate).rounded()
            guard time >= 0, frame.isFinite, frame < Double(AVAudioFramePosition.max) else {
                throw Failure.invalidPosition
            }
            try seekLocked(to: AVAudioFramePosition(frame), lease: lease)
            return
        }
        if let failure {
            cache?.cancel()
            throw failure
        }
        if let cache, time == 0 {
            try adopt(cache)
        } else {
            // A later start replaces the download from the start with one from there.
            cache?.cancel()
            try request(at: time, frame: nil, kind: .seek)
        }
        try waitUntilReady(lease: lease)
    }

    func seek(to frame: AVAudioFramePosition, lease: UInt64) throws {
        condition.lock()
        defer { condition.unlock() }
        try seekLocked(to: frame, lease: lease)
    }

    func cancel() {
        networkChanges.unregister(self)
        condition.lock()
        defer { condition.unlock() }
        failure = .cancelled
        reconnectID &+= 1
        reconnectPending = false
        cancelTask()
        if let parser { AudioFileStreamClose(parser) }
        parser = nil
        converter = nil
        converterInputs = nil
        close(store)
        store = nil
        close(spare?.store)
        spare = nil
        chunks.removeAll()
        bufferedFrames = 0
        session?.invalidateAndCancel()
        session = nil
        condition.broadcast()
    }

    func read(maxFrames: AVAudioFrameCount, lease: UInt64) throws -> AVAudioPCMBuffer? {
        guard maxFrames > 0 else { return nil }
        condition.lock()
        defer { condition.unlock() }
        activeReaders += 1
        lastReadAt = clock.now()
        defer { activeReaders -= 1 }
        try checkLease(lease)
        guard let outputFormat,
            let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: maxFrames)
        else { throw Failure.property(kAudioFormatUnsupportedDataFormatError) }
        var count = 0
        var readGeneration = generation
        while count < Int(maxFrames) {
            try checkLease(lease)
            if readGeneration != generation {
                // A seek supersedes any partially filled read from the old position.
                count = 0
                readGeneration = generation
            }
            if let failure, bufferedFrames == 0 {
                if count > 0 { break }
                throw failure
            }
            decodeAvailable()
            let isFinal = converterEnded || failure != nil || unreadable != nil
            let available = isFinal ? bufferedFrames : max(0, bufferedFrames - remainderFrames)
            if available > 0 {
                let copied = min(available, Int(maxFrames) - count)
                drain(into: output, offset: count, count: copied)
                count += copied
                nextFrame += AVAudioFramePosition(copied)
                decodeAvailable()
            } else if let failure {
                if count > 0 { break }
                throw failure
            } else if let unreadable {
                if count > 0 { break }
                throw unreadable
            } else if songEnded {
                break
            } else {
                waitForProgress()
            }
        }
        guard count > 0 else { return nil }
        output.frameLength = AVAudioFrameCount(count)
        return output
    }

    // Unless stated otherwise, methods below run with `condition` locked. Neither parser callback locks it again.
    private func checkLease(_ lease: UInt64) throws {
        guard lease == activeLease, failure != .cancelled else { throw Failure.cancelled }
    }

    private func seekLocked(to frame: AVAudioFramePosition, lease: UInt64) throws {
        try checkLease(lease)
        guard frame >= 0, let outputFormat else { throw Failure.invalidPosition }
        if keepsDownload, let stored = try storedPiece(for: frame) ?? waitForDownload(to: frame, lease: lease) {
            playStored(from: frame, in: stored.piece, fromSpare: stored.spare)
        } else {
            try request(at: Double(frame) / outputFormat.sampleRate, frame: frame, kind: .seek)
        }
        try waitUntilReady(lease: lease)
    }

    /// The newest piece whose packets already hold this frame, in the stretch decoding reads if it can.
    private func storedPiece(for frame: AVAudioFramePosition) -> (spare: Bool, piece: Int)? {
        let downloading = pieces.indices.last { pieces[$0].holds(frame) }.map { (spare: false, piece: $0) }
        let setAside = spare.flatMap { stretch in
            stretch.pieces.indices.last { stretch.pieces[$0].holds(frame) }.map { (spare: true, piece: $0) }
        }
        return decodesSpare ? setAside ?? downloading : downloading ?? setAside
    }

    /// The stretch decoding reads.
    private var decodedPieces: [Piece] { decodesSpare ? spare?.pieces ?? [] : pieces }
    private var decodedStore: ProgressivePacketStore? { decodesSpare ? spare?.store : store }

    /// Waits briefly for the running download to reach a frame just past it, which is usually sooner
    /// than a new transcode starts, and keeps the song in one piece for the song cache.
    private func waitForDownload(to frame: AVAudioFramePosition, lease: UInt64) throws -> (spare: Bool, piece: Int)? {
        guard let outputFormat, let index = pieces.indices.last, isDownloading, !downloadEnded, !reconnectPending,
            let end = pieces[index].endFrame, frame >= end, let startedAt = responseStartedAt
        else { return nil }
        let started = clock.now()
        let elapsed = started - startedAt
        let received = Double(pieces[index].encodedFrames)
        guard elapsed >= 0.25, received > 0 else { return nil }
        let shortfall = Double(frame - end)
        guard shortfall <= 10 * outputFormat.sampleRate, shortfall * elapsed / received <= 1 else { return nil }
        let deadline = started + 2
        while true {
            try checkLease(lease)
            if let piece = storedPiece(for: frame) { return piece }
            guard pieces.indices.last == index, !pieces[index].ended, isDownloading else { return nil }
            let now = clock.now()
            guard now < deadline else { return nil }
            if clock.observeAdvances != nil {
                waitForProgress()
            } else {
                waitForProgress(until: Date(timeIntervalSinceNow: max(0.01, deadline - now)))
            }
        }
    }

    /// Seeks inside the stored packets: no request, and the download carries on.
    private func playStored(from frame: AVAudioFramePosition, in piece: Int, fromSpare: Bool) {
        StreamDiagnostics.recordStoredSeek(
            songID: songID, position: outputFormat.map { Double(frame) / $0.sampleRate } ?? 0)
        chunks.removeAll()
        chunkHead = 0
        bufferedFrames = 0
        positionReady = false
        nextFrame = frame
        generation &+= 1
        decodesSpare = fromSpare
        decodePiece = piece
        decodeFrom = frame
        converter = nil
        converterInputs = nil
        converterEnded = false
        failedConversion = nil
        unreadable = nil
        framesToSkip = 0
        if failure != .cancelled { failure = nil }
        openingDeadline = clock.now() + timeout
        decodeAvailable()
        condition.broadcast()
    }

    private var startsAtWholeSeconds: Bool { Self.seekParameter(forPath: url.path(percentEncoded: false)).inSeconds }

    /// Whether an answer of `length` bytes to a request from `time` holds the song from its first second. A server that
    /// can't start a conversion later sends the whole song again. Byte ranges alone don't show that: Navidrome, asked a
    /// second time for a stretch it has converted, sends the finished file with ranges, and it begins where it was
    /// asked to. The length tells them apart: a stretch is as long as the rest of the song at the bitrate asked for.
    ///
    /// In the original quality there is no bitrate to go by. allstarr cuts such a song where it was asked to, sends it
    /// with ranges and names its start (`statedStart`): taken for the whole song, the sound ran ahead of the time and
    /// the lyrics by as much as had been cut.
    static func answersFromTheStart(
        length: Int64, time: TimeInterval, statedStart: TimeInterval? = nil, acceptsRanges: Bool,
        fullFileLength: Int64?, bitrate: Double?, duration: TimeInterval?
    ) -> Bool {
        if let statedStart { return statedStart <= 0 }
        if length == fullFileLength { return true }
        guard acceptsRanges else { return false }
        guard let bitrate, bitrate > 0, let duration, duration > time else { return true }
        return Double(length) > 1.25 * (duration - time) * bitrate / 8
    }

    /// The bitrate the address asks the server to convert to, in bits per second.
    static func requestedBitrate(in url: URL) -> Double? {
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            guard let value = item.value.flatMap(Double.init) else { continue }
            if item.name.caseInsensitiveCompare("audioBitRate") == .orderedSame { return value }
            if item.name.caseInsensitiveCompare("maxBitRate") == .orderedSame { return value * 1_000 }
        }
        return nil
    }

    /// The query parameter that starts a transcode at an offset on the server behind `path`.
    static func seekParameter(forPath path: String) -> (name: String, inSeconds: Bool) {
        if path.hasSuffix("/rest/getTranscodeStream.view") { return ("offset", true) }
        if path.hasSuffix("/rest/stream.view") || path.hasSuffix("/rest/stream") { return ("timeOffset", true) }
        return ("startTimeTicks", false)
    }

    /// Gives the conversion asked for an id of its own in the address: the play's id, where it starts and its
    /// bitrate. Jellyfin keeps one converted file per play session and container and hands it to every later
    /// request in that session, whatever start or bitrate that one asks for (allstarr read this from Jellyfin's
    /// source). So the request for the song's start after a stream that began at 11 s was answered with
    /// the audio from 11 s again, and a reconnect or a reload under the same id would get the old stretch too.
    /// Jellyfin's own apps use a new id for every conversion. The play's reports keep the play's own id.
    static func nameConversion(in query: inout [URLQueryItem], startTicks: Int64) {
        guard let index = query.firstIndex(where: { $0.name.caseInsensitiveCompare("playSessionId") == .orderedSame }),
            let play = query[index].value, !play.isEmpty
        else { return }
        let bitrate = query.first { $0.name.caseInsensitiveCompare("audioBitRate") == .orderedSame }?.value ?? ""
        query[index].value = "\(play)-\(startTicks)-\(bitrate)"
    }

    private func request(
        at time: TimeInterval, frame: AVAudioFramePosition?, kind: RequestKind, reason: String = "request"
    ) throws {
        let ticks = time * 10_000_000
        guard time >= 0, time.isFinite, ticks < Double(Int.max), timeout > 0, timeout.isFinite else {
            throw Failure.invalidPosition
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Failure.invalidURL }
        var query = components.queryItems ?? []
        // Each server names the start differently: Jellyfin takes ticks; Subsonic's stream takes `timeOffset` and
        // OpenSubsonic's transcode stream `offset`, both in whole seconds.
        let seek = Self.seekParameter(forPath: components.path)
        query.removeAll { $0.name == seek.name }
        let requestTicks = ignoresStartTime ? 0 : Int64(ticks)
        if requestTicks > 0 {
            let value = seek.inSeconds ? String(Int64(time.rounded(.down))) : String(requestTicks)
            query.append(URLQueryItem(name: seek.name, value: value))
        }
        Self.nameConversion(in: &query, startTicks: requestTicks)
        components.queryItems = query.isEmpty ? nil : query
        guard let requestURL = components.url, let session else { throw Failure.invalidURL }

        try beginResponse(at: time, frame: frame, kind: kind)
        try validateURL(requestURL)
        var request = URLRequest(url: requestURL)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue(nil, forHTTPHeaderField: "Range")
        requestCount += 1
        request.setValue(String(requestCount), forHTTPHeaderField: "X-Songbird-Attempt")
        request = try reconnectRequest?(request) ?? request
        guard let updatedURL = request.url else { throw Failure.invalidURL }
        try validateURL(updatedURL)
        let next = session.dataTask(with: request)
        task = next
        StreamDiagnostics.recordRequest(
            songID: songID, route: "transcode", offset: requestTicks, attempt: requestCount, reason: reason)
        if ignoresStartTime && time > 0 {
            StreamDiagnostics.recordOffsetFallback(songID: songID, position: time, reason: "remembered")
        }
        next.resume()
        startWatchdog()
        condition.broadcast()
    }

    /// Takes over the original's download a `StreamCache` already has running from its first byte,
    /// in place of a request of our own. Its bytes arrive in order, and it ends once every
    /// byte is in, even if the server leaves the connection open.
    private func adopt(_ cache: StreamCache) throws {
        try beginResponse(at: 0, frame: nil, kind: .seek)
        // The cache made this download's request.
        requestCount += 1
        if let length = cache.knownLength {
            fullFileLength = length
            offsetMemory.record(fullFileLength: length, ignoresStartTime: ignoresStartTime)
        }
        let feed = CacheFeed(cache: cache)
        self.feed = feed
        cache.forwardBytes(
            receive: { [weak self] data in self?.feedReceived(data, from: feed) },
            finish: { [weak self] error in self?.feedFinished(error, from: feed) }
        )
        startWatchdog()
        condition.broadcast()
    }

    /// Readies a new response: its stretch, its piece and a fresh parser.
    private func beginResponse(at time: TimeInterval, frame: AVAudioFramePosition?, kind: RequestKind) throws {
        switch kind {
        case .leadIn: try setStretchAside()
        case .reconnect where store != nil: break
        default: try startStretch()
        }
        cancelTask()
        reconnectID &+= 1
        reconnectPending = false
        if let parser { AudioFileStreamClose(parser) }
        parser = nil
        if kind == .seek {
            chunks.removeAll()
            chunkHead = 0
            bufferedFrames = 0
            hasAudio = false
            positionReady = false
            nextFrame = frame ?? 0
            generation &+= 1
        }
        let runs = store?.runs.count ?? 0
        pieces.append(
            Piece(
                time: time, frame: frame, discards: ignoresStartTime && time > 0, firstRun: runs, endRun: runs
            ))
        // Until the stretch's first packet, the bytes are kept to find where the header ends.
        headerBytes = keepsDownload && runs == 0 ? Data() : nil
        downloadEnded = false
        failure = nil
        if kind != .reconnect {
            downloadFailure = nil
            shortEndTime = nil
        }
        resetResponse()
        lastDataAt = clock.now()
        // Reconnects share the original startup allowance; an explicit seek starts a new opening.
        if kind == .seek { openingDeadline = lastDataAt + timeout }

        var streamID: AudioFileStreamID?
        let status = AudioFileStreamOpen(
            Unmanaged.passUnretained(self).toOpaque(),
            { client, stream, property, _ in
                Unmanaged<ProgressiveStream>.fromOpaque(client).takeUnretainedValue().receive(
                    property: property, from: stream)
            },
            { client, byteCount, packetCount, data, descriptions in
                Unmanaged<ProgressiveStream>.fromOpaque(client).takeUnretainedValue().receive(
                    data: data, byteCount: byteCount, packetCount: packetCount, descriptions: descriptions
                )
            },
            typeHint,
            &streamID
        )
        guard status == noErr, let streamID else {
            if let streamID { AudioFileStreamClose(streamID) }
            failure = .open(status)
            condition.broadcast()
            throw Failure.open(status)
        }
        parser = streamID
    }

    /// Starts a new stretch of the song, in a new file so a finished one handed to the cache never changes.
    private func startStretch() throws {
        let file =
            keepsDownload
            ? directory.appending(path: "transcode-\(UUID().uuidString).\(fileExtension)") : nil
        let next = try ProgressivePacketStore(file: file)
        close(store)
        close(spare?.store)
        store = next
        pieces.removeAll()
        spare = nil
        decodesSpare = false
        headerPiece = nil
        decodePiece = 0
        decodeRun = 0
        decodeFrom = nil
        converter = nil
        converterInputs = nil
        converterEnded = false
        failedConversion = nil
        unreadable = nil
        framesToSkip = 0
        remainderFrames = 0
    }

    /// Sets the stretch that reached the end aside, decoding on, so the lead-in gets a file of its own.
    private func setStretchAside() throws {
        guard let current = store else { throw Failure.cancelled }
        let next = try ProgressivePacketStore(
            file: directory.appending(path: "transcode-\(UUID().uuidString).\(fileExtension)")
        )
        spare = Stretch(store: current, pieces: pieces)
        decodesSpare = true
        store = next
        pieces.removeAll()
        headerPiece = nil
    }

    private func close(_ store: ProgressivePacketStore?) {
        if let file = store?.file, file == handingOver {
            store?.close(keepingFile: true)
            leftoverFile = file
        } else {
            store?.close()
        }
    }

    private func finishHandover() {
        condition.lock()
        handingOver = nil
        let leftover = leftoverFile
        leftoverFile = nil
        condition.unlock()
        if let leftover { try? FileManager.default.removeItem(at: leftover) }
    }

    private func resetResponse() {
        responseFailure = nil
        responseReason = nil
        responseBytes = 0
        responseLength = nil
        responseStartedAt = nil
    }

    private var timeout: TimeInterval { standIn?.startupTimeout(insteadOf: ordinaryTimeout) ?? ordinaryTimeout }

    private func waitUntilReady(lease: UInt64) throws {
        let openingGeneration = generation
        while true {
            guard openingGeneration == generation else { throw Failure.cancelled }
            try checkLease(lease)
            // Buffered audio remains ready while a failed response is being reopened.
            if outputFormat != nil, positionReady || songEnded || unreadable != nil { return }
            if let failure { throw failure }
            let now = clock.now()
            if now >= openingDeadline {
                recordStartupRetry(reason: "stall", decision: "startup-timeout")
                terminalFailure(startupFailure, reason: startupFailureReason)
                // The position never became playable, so the opening fails even with audio stored elsewhere.
                failure = failure ?? .timedOut
                continue
            }
            let deadline = reconnectPending ? min(reconnectDueAt, openingDeadline) : openingDeadline
            if clock.observeAdvances != nil {
                waitForProgress()
            } else {
                waitForProgress(until: Date(timeIntervalSinceNow: max(0.01, deadline - now)))
            }
        }
    }

    private func waitForProgress(until deadline: Date? = nil) {
        var interval = deadline.map { min(timeout, max(0, $0.timeIntervalSinceNow)) } ?? timeout
        if let conversionDeadline {
            let now = DispatchTime.now().uptimeNanoseconds
            let end = conversionDeadline.uptimeNanoseconds
            interval = min(interval, end > now ? Double(end - now) / 1_000_000_000 : 0)
        }
        _ = condition.wait(until: Date(timeIntervalSinceNow: interval))
        checkConversionDeadline()
    }

    enum ConversionCheck { case running, expired, held }

    /// Whether a conversion has used up its time. A check that comes long after the deadline means that the system
    /// had stopped the whole app, and the converter with it.
    static func conversionCheck(deadline: DispatchTime, now: DispatchTime) -> ConversionCheck {
        guard now >= deadline else { return .running }
        return now < deadline + 1 ? .expired : .held
    }

    private static func makeDecodingQueue() -> DispatchQueue {
        DispatchQueue(label: "Playback progressive decode", qos: .userInitiated)
    }

    /// A conversion takes milliseconds. After this long it is taken for stuck, soon enough that the audio decoded
    /// before it usually lasts until another converter has taken over.
    private static let stuckAfter: TimeInterval = 2
    /// How many stuck converters a song may leave behind. Without it, conversions that are only slow and come back too
    /// late each time would start it over for good. `StuckConverters` has the limit for the whole app.
    private static let stuckLimit = 2

    /// Whether another converter can take over from a stuck one. Without a file each packet is handed over only once,
    /// and there is nothing to start over from.
    private var canStartOver: Bool { stuckConversions < Self.stuckLimit && decodedStore?.file != nil }

    /// Gives the running conversion its time, from now on.
    private func startConversionDeadline() {
        let time =
            canStartOver && conversion.stuck.hasRoom ? min(ordinaryTimeout, Self.stuckAfter) : ordinaryTimeout
        conversionExtension = ordinaryTimeout - time
        setConversionDeadline(after: time)
    }

    private func setConversionDeadline(after time: TimeInterval) {
        let id = conversionID
        let deadline = DispatchTime.now() + time
        conversionDeadline = deadline
        reconnectQueue.asyncAfter(deadline: deadline) { [weak self] in
            guard let self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            if self.conversionID == id { self.checkConversionDeadline() }
        }
    }

    private func checkConversionDeadline() {
        guard let deadline = conversionDeadline else { return }
        switch Self.conversionCheck(deadline: deadline, now: .now()) {
        case .running: return
        case .held: return startConversionDeadline()
        case .expired: break
        }
        guard failure == nil else {
            // The song has failed or was closed, but its converter still runs.
            conversion.stuck.add()
            abandonConversion()
            return
        }
        if canStartOver, conversion.stuck.addIfRoom() { return leaveStuckConverter() }
        if conversionExtension > 0 {
            // Another song has left the last converter behind that the app may since this conversion began.
            let time = conversionExtension
            conversionExtension = 0
            return setConversionDeadline(after: time)
        }
        conversion.stuck.add()
        abandonConversion()
        let error = Failure.decode("Audio conversion timed out")
        terminalFailure(error, reason: "decode")
        // A converter cannot be interrupted. Its queue keeps its inputs alive, but readers and
        // cancellation must be able to leave even if Core Audio never returns.
        failure = error
        converter = nil
        converterInputs = nil
        condition.broadcast()
    }

    /// Leaves the running conversion to itself. Decoding, if there is more, continues on a thread of its own.
    private func abandonConversion() {
        decodingRun &+= 1
        conversionID &+= 1
        conversionDeadline = nil
        decodingQueue = Self.makeDecodingQueue()
        decodingScheduled = false
    }

    /// Core Audio's converter now and then never returns: its thread spins inside `AudioConverterFillComplexBuffer`.
    /// It can't be interrupted, so it is left behind, and a new converter on a thread of its own goes on from where
    /// the audio ends, out of the stored packets.
    private func leaveStuckConverter() {
        log(event: "converter-stuck", reason: "decode")
        stuckConversions += 1
        abandonConversion()
        // Without a converter, a seek during the wait has already said where to go on.
        if converter != nil { startConverterOver(from: convertedTo) }
        decodeAvailable()
        condition.broadcast()
    }

    /// Has the next converter go on from a frame of the piece being decoded, out of the stored packets.
    private func startConverterOver(from frame: AVAudioFramePosition) {
        converter = nil
        converterInputs = nil
        framesToSkip = 0
        decodeFrom = frame
    }

    /// A converter gave an error. The packets it read are still on the device, so another one reads them again. Core
    /// Audio gives the same error for a damaged packet each time, and another download of a damaged file would hold it
    /// too, so the converters after that start further on, up to a second for a song that is still downloading. One bad
    /// packet then costs a moment of the song, and a loaded song needs no server. The song is requested again only if
    /// that doesn't help either. An error in the last second ends the song.
    private func conversionFailed(_ error: Failure) {
        guard let outputFormat, decodedPieces.indices.contains(decodePiece) else { return decodeFailed(error) }
        var failed = failedConversion ?? FailedConversion(frame: convertedTo)
        failed.attempts += 1
        if failed.attempts == 1 { log(event: "converter-error", reason: "decode") }
        let piece = decodedPieces[decodePiece]
        let end = piece.ended ? piece.playableEnd : nil
        let packetFrames = AVAudioFramePosition(piece.inputFormat?.streamDescription.pointee.mFramesPerPacket ?? 0)
        let longest = AVAudioFramePosition(UnreadableAudio.longestSilence * outputFormat.sampleRate)
        // Small steps lose little of the audio around a bad packet; past a second they would only take long.
        if failed.attempts > 1 { failed.skipped += failed.skipped < longest ? max(4096, packetFrames) : longest }
        failedConversion = failed
        let target = failed.frame + failed.skipped
        let isStored = decodedStore?.file != nil
        if isStored, end.map({ target < $0 }) ?? true {
            if failed.skipped <= longest || decodedPieces.last?.reachedEnd == true {
                return startConverterOver(from: target)
            }
        } else if let end, piece.reachedEnd ? end - failed.frame <= longest : isStored {
            return pieceDecoded()
        }
        decodeFailed(error)
    }

    /// Passes over what no converter could read, up to where the audio goes on: with silence, which keeps the song's
    /// timeline, or past a second by throwing it to the reader, for the player to seek past as in a damaged file.
    private func passUnreadable(upTo end: AVAudioFramePosition) {
        guard let failed = failedConversion, let rate = outputFormat?.sampleRate else { return }
        failedConversion = nil
        let end = min(end, leadInJoin ?? end)
        if Double(end - failed.frame) > UnreadableAudio.longestSilence * rate {
            unreadable = UnreadableAudio(start: Double(failed.frame) / rate, end: Double(end) / rate)
            condition.broadcast()
        } else {
            appendSilence(end - failed.frame)
        }
    }

    private func appendSilence(_ frames: AVAudioFramePosition) {
        guard frames > 0, let outputFormat,
            let silence = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames)),
            let channels = silence.floatChannelData
        else { return }
        silence.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<Int(outputFormat.channelCount) {
            channels[channel].update(repeating: 0, count: Int(frames))
        }
        chunks.append(PCMChunk(buffer: silence, offset: 0))
        bufferedFrames += Int(frames)
    }

    /// Ends the running response's download at once, so no connection is left behind.
    private func cancelTask() {
        watchdog?.cancel()
        watchdog = nil
        task?.cancel()
        task = nil
        if let feed {
            self.feed = nil
            feed.cache.cancel()
        }
    }

    /// A response of ours, or an adopted download, is running.
    private var isDownloading: Bool { task != nil || feed != nil }

    /// Ends the response with a failure of its own; a retryable one reconnects where the download stopped.
    private func fail(_ error: Failure) {
        guard failure == nil else { return }
        if error == .noAudio {
            endDownload()
            scheduleReconnect(error: error, reason: "EOF")
            return
        }
        let retryable: Bool
        switch error {
        case .network, .timedOut: retryable = true
        case .parse, .decode: retryable = hasAudio || responseFailure != nil || reconnectPolicy.attempts > 0
        default: retryable = false
        }
        if retryable {
            endDownload()
            scheduleReconnect(error: responseFailure ?? error, reason: responseReason ?? failureReason(error))
            return
        }
        terminalFailure(error, reason: failureReason(error))
    }

    /// A failure the stored packets can't help with. A retryable one fetches the song again from the decoded end,
    /// keeping the audio before it; the stored packets after it are dropped.
    private func decodeFailed(_ error: Failure) {
        guard failure == nil else { return }
        endDownload()
        keepDecodedStretchOnly()
        guard hasAudio || reconnectPolicy.attempts > 0 else {
            log(event: "failure", reason: failureReason(error))
            reconnectID &+= 1
            reconnectPending = false
            failure = error
            condition.broadcast()
            return
        }
        if decodePiece + 1 < pieces.count { pieces.removeSubrange((decodePiece + 1)...) }
        // What was downloaded past here is given up. With its end still in place the song would seem to be over.
        if pieces.indices.contains(decodePiece) { pieces[decodePiece].reachedEnd = false }
        converter = nil
        converterInputs = nil
        converterEnded = true
        scheduleReconnect(error: error, reason: failureReason(error), kind: .recover)
    }

    /// Keeps only the stretch decoding reads, so a recovery starts over from it as with one stretch.
    private func keepDecodedStretchOnly() {
        guard let setAside = spare else { return }
        if decodesSpare {
            close(store)
            store = setAside.store
            pieces = setAside.pieces
            headerPiece = nil
        } else {
            close(setAside.store)
        }
        spare = nil
        decodesSpare = false
    }

    private func endDownload() {
        cancelTask()
        downloadEnded = true
        if let index = pieces.indices.last { pieces[index].ended = true }
    }

    /// No more audio will download. What's stored still plays; the failure surfaces after it.
    private func terminalFailure(_ error: Failure, reason: String) {
        log(event: "failure", reason: reason)
        reconnectID &+= 1
        reconnectPending = false
        endDownload()
        downloadFailure = error
        surfaceDownloadFailure()
        // A lead-in that gives up leaves the stretch beside it playing; the song is as loaded as it gets.
        if spare != nil { reportEnd() }
        condition.broadcast()
    }

    /// Whether decoding has used every stored packet of the last piece.
    private var decodeCaughtUp: Bool {
        guard outputFormat != nil, let last = pieces.indices.last else { return true }
        guard decodePiece == last else { return false }
        if converterEnded { return true }
        return converter == nil && pieces[last].endRun == pieces[last].firstRun && pieces[last].ended
    }

    private var songEnded: Bool {
        let pieces = decodedPieces
        return converterEnded && pieces.indices.contains(decodePiece) && pieces[decodePiece].reachedEnd
    }

    // A lead-in's failure never reaches a reader of the stretch beside it.
    private func surfaceDownloadFailure() {
        guard failure == nil, let downloadFailure, !reconnectPending, !decodesSpare, decodeCaughtUp else { return }
        failure = downloadFailure
        condition.broadcast()
    }

    /// Carries decoding on in the other stretch when the one it reads stops short and the other holds
    /// the audio from there: a lead-in hands over to the stretch after it, and a dead zone in the
    /// lead-in plays on from the stretch beside it.
    private func continueInOtherStretch() -> Bool {
        guard spare != nil, outputFormat != nil else { return false }
        let frame = nextFrame + AVAudioFramePosition(bufferedFrames)
        let other = decodesSpare ? pieces : spare?.pieces ?? []
        guard let piece = other.indices.last(where: { other[$0].holds(frame) }) else { return false }
        decodesSpare.toggle()
        decodePiece = piece
        decodeFrom = frame
        converter = nil
        converterInputs = nil
        converterEnded = false
        failedConversion = nil
        framesToSkip = 0
        remainderFrames = 0
        return true
    }

    /// The later stretch owns the overlap; the cancelled lead-in must not flush an artificial end into it.
    private var leadInJoin: AVAudioFramePosition? {
        guard !decodesSpare, !leadInIsCacheable else { return nil }
        return spare?.pieces.first?.startFrame
    }

    private func continuePastLeadIn() -> Bool {
        guard let join = leadInJoin, nextFrame + AVAudioFramePosition(bufferedFrames) >= join else { return false }
        return continueInOtherStretch()
    }

    /// Tells the completion handler, off this lock, that the song has loaded without a file to keep.
    private func reportEnd() {
        guard let completion, !reportedEnd else { return }
        reportedEnd = true
        reconnectQueue.async { completion(nil) }
    }

    /// How a song that never started gave up: on the server's error answer if it gave one, else as a stall.
    private var startupFailure: Failure { serverErrorStatus.map(Failure.httpStatus) ?? .timedOut }
    private var startupFailureReason: String { serverErrorStatus == nil ? "stall" : "server" }

    private func failureReason(_ error: Failure) -> String {
        switch error {
        case .timedOut: "stall"
        case .network, .httpStatus, .unplayable: "reset"
        case .noAudio: "EOF"
        case .storageFull: "storage"
        default: "decode"
        }
    }

    private func log(event: String, reason: String, position: TimeInterval? = nil) {
        let position =
            position ?? outputFormat.map { Double(nextFrame + AVAudioFramePosition(bufferedFrames)) / $0.sampleRate }
            ?? pieces.last?.time ?? 0
        StreamDiagnostics.record(
            songID: songID, route: "transcode", event: event, bytes: receivedBytes,
            elapsed: clock.now() - openedAt, reason: reason,
            attempt: requestCount, position: position
        )
    }

    private func scheduleReconnect(
        error: Failure, reason: String, kind: RequestKind = .reconnect, immediately: Bool = false
    ) {
        guard failure == nil, !reconnectPending else { return }
        if !hasAudio, clock.now() >= openingDeadline {
            recordStartupRetry(reason: reason, decision: "startup-timeout")
            terminalFailure(startupFailure, reason: startupFailureReason)
            return
        }
        let (time, frame) = kind == .recover ? decodedEnd : downloadEnd
        if kind == .reconnect, let frame, let stop = leadInStop, frame >= stop {
            // The stretch beside the lead-in holds the rest, and a lead-in in pieces can't be cached.
            stopLeadIn()
            return
        }
        let backoff: TimeInterval
        if immediately {
            backoff = 0
        } else if let delay = reconnectPolicy.nextDelay() {
            backoff = delay
        } else if kind == .reconnect, let outputFormat, let frame,
            decodesSpare || Double(frame - nextFrame) > 10 * outputFormat.sampleRate
        {
            // While the file still holds a good part of the song, or playback reads the stretch beside
            // the lead-in, keep trying for the rest.
            backoff = reconnectPolicy.delays.last ?? 1
        } else {
            if !hasAudio { recordStartupRetry(reason: reason, decision: "exhausted") }
            terminalFailure(error, reason: reason)
            return
        }
        if !hasAudio { recordStartupRetry(reason: reason, decision: "retry", delay: backoff) }
        cancelTask()
        reconnectPending = true
        reconnectID &+= 1
        let id = reconnectID
        reconnectDueAt = clock.now() + backoff
        bytesSinceReconnect = 0
        log(event: "failure", reason: reason, position: time)
        let work = DispatchWorkItem { [weak self] in
            self?.reconnect(at: time, frame: frame, id: id, reason: reason, kind: kind)
        }
        if immediately { reconnectQueue.async(execute: work) } else { clock.schedule(backoff, reconnectQueue, work) }
        condition.broadcast()
    }

    /// Where the download stopped: the end of its last stored packet.
    private var downloadEnd: (time: TimeInterval, frame: AVAudioFramePosition?) {
        guard let piece = pieces.last else { return (0, nil) }
        guard let outputFormat, let frame = piece.endFrame else { return (piece.time, piece.frame) }
        return (Double(frame) / outputFormat.sampleRate, frame)
    }

    private var decodedEnd: (time: TimeInterval, frame: AVAudioFramePosition?) {
        guard let outputFormat else { return (pieces.last?.time ?? 0, nil) }
        let frame = nextFrame + AVAudioFramePosition(bufferedFrames)
        return (Double(frame) / outputFormat.sampleRate, frame)
    }

    private func recordStartupRetry(reason: String, decision: String, delay: TimeInterval = 0) {
        StreamDiagnostics.recordStartupRetry(
            songID: songID, route: "transcode", reason: reason, decision: decision,
            attempt: requestCount, delay: delay,
            remaining: openingDeadline - clock.now()
        )
    }

    private func reconnect(
        at time: TimeInterval, frame: AVAudioFramePosition?, id: UInt64, reason: String, kind: RequestKind
    ) {
        condition.lock()
        defer { condition.unlock() }
        guard failure == nil, reconnectPending, reconnectID == id else { return }
        if !hasAudio, clock.now() >= openingDeadline {
            recordStartupRetry(reason: reason, decision: "startup-timeout")
            terminalFailure(startupFailure, reason: startupFailureReason)
            return
        }
        log(event: "reconnect", reason: reason, position: time)
        do { try request(at: time, frame: outputFormat == nil ? nil : frame, kind: kind, reason: reason) } catch {
            terminalFailure((error as? Failure) ?? .network("Could not reopen the stream"), reason: "reset")
        }
    }

    private func startWatchdog() {
        guard watchdog == nil, clock.observeAdvances == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: reconnectQueue)
        let interval = max(0.01, min(1, reconnectPolicy.stallTimeout / 2))
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.checkForStall() }
        watchdog = timer
        timer.resume()
    }

    private func checkForStall() {
        condition.lock()
        defer { condition.unlock() }
        guard failure == nil, isDownloading, !downloadEnded else { return }
        let now = clock.now()
        let reading = activeReaders > 0 || now - lastReadAt <= reconnectPolicy.stallTimeout
        guard hasAudio, reading, now - lastDataAt >= reconnectPolicy.stallTimeout else { return }
        endResponse(error: .network("The audio stream stalled"), reason: "stall")
    }

    func networkDidChange() {
        reconnectQueue.async { [weak self] in
            guard let self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            guard self.failure == nil, self.isDownloading, !self.downloadEnded,
                self.clock.now() - self.lastDataAt >= 0.75
            else { return }
            if let feed = self.feed {
                // The cache owns the adopted response and can resume at its exact byte offset.
                feed.cache.networkDidChange()
                return
            }
            self.endResponse(error: .network("The network path changed"), reason: "network-change", immediately: true)
        }
    }

    /// Ends the download's current response. A failure reconnects right away, while the stored audio
    /// keeps playing, so the rest of the song arrives as soon as the connection allows.
    private func endResponse(error: Failure?, reason: String, immediately: Bool = false) {
        endDownload()
        responseFailure = error
        responseReason = reason
        if let error, !(reason == "stall" && holdsWholeSong) {
            scheduleReconnect(error: error, reason: reason, immediately: immediately)
        } else if let index = pieces.indices.last {
            finishPiece(index)
        }
        decodeAvailable()
        condition.broadcast()
    }

    /// The song's audio has arrived to its very end. Some servers keep the connection open after the last byte, which
    /// looks like a stall; asking again from the end only makes them prepare the song once more.
    private var holdsWholeSong: Bool {
        guard let expectedDuration, let outputFormat, let piece = pieces.last, piece.hasAudio, let end = piece.endFrame
        else { return false }
        return abs(Double(end) / outputFormat.sampleRate - expectedDuration) < 0.25
    }

    /// The latest response is the reconnect sent where an earlier one ended short, and it brought no audio.
    private var answersShortEnd: Bool {
        guard let shortEnd = shortEndTime, let piece = pieces.last else { return false }
        return piece.time == shortEnd && !piece.hasAudio && !piece.discards
    }

    // A clean end is the song's end unless it came early or brought no audio.
    private func finishPiece(_ index: Int) {
        let piece = pieces[index]
        let end = outputFormat.flatMap { format in piece.endFrame.map { Double($0) / format.sampleRate } } ?? piece.time
        let early = expectedDuration.map { end < $0 - 2 } ?? false
        let decoded = piece.inputFormat != nil && piece.encodedFrames > AVAudioFramePosition(piece.primingFrames)
        let stretchHasAudio = hasAudio || pieces.contains { $0.hasAudio }
        if early, index == pieces.indices.last, answersShortEnd {
            // The reconnect from where the last response stopped came back without audio: the server holds no
            // more of the song. Reconnecting again would only loop until the retries ran out and fail a song
            // whose audio has all arrived. The piece that brought the last audio ends the song too, so its
            // encoder padding is trimmed if decoding hasn't finished it yet.
            if let last = pieces.indices.last(where: { pieces[$0].hasAudio }) { pieces[last].reachedEnd = true }
            pieces[index].reachedEnd = true
        } else if early {
            shortEndTime = stretchHasAudio ? downloadEnd.time : nil
            scheduleReconnect(error: .network("The audio stream ended early"), reason: "EOF")
        } else if (!stretchHasAudio || (!piece.hasAudio && expectedDuration == nil)) && !(piece.discards && decoded) {
            scheduleReconnect(error: .noAudio, reason: "EOF")
        } else {
            pieces[index].reachedEnd = true
        }
    }

    /// The whole song as the server sent it goes to the song cache; any other end only reports.
    private func takeCompletion() -> URL?? {
        guard completion != nil, let index = pieces.indices.last, pieces[index].reachedEnd, failure == nil else {
            return nil
        }
        if !reportedFile, headerPiece == index, pieces[index].firstRun == 0, pieces[index].origin == 0,
            let file = store?.file
        {
            reportedFile = true
            reportedEnd = true
            handingOver = file
            return .some(file)
        }
        guard !reportedEnd else { return nil }
        reportedEnd = true
        return .some(nil)
    }

    /// A kept stretch that reached the end without the song's start needs a lead-in.
    private var needsLeadIn: Bool {
        keepsDownload && spare == nil && failure == nil && pieces.last?.reachedEnd == true
            && (pieces.first.map { $0.origin > 0 } ?? false)
    }

    /// Fetches the song from its start into a file of its own while the stretch that reached the end
    /// plays on, so seeks back play from the phone. Never two downloads at once: this one
    /// starts only after that stretch is whole.
    private func startLeadIn() {
        do { try request(at: 0, frame: 0, kind: .leadIn) } catch {
            terminalFailure((error as? Failure) ?? .network("Could not open the lead-in"), reason: "reset")
        }
    }

    /// Downloads a second beyond the join so decoding has real trailing packets instead of
    /// flushing a truncated response. A lead-in that can become the song cache's copy goes to the end.
    private var leadInStop: AVAudioFramePosition? {
        guard let start = spare?.pieces.first?.startFrame, let outputFormat else { return nil }
        return start + AVAudioFramePosition(outputFormat.sampleRate)
    }

    private var leadInIsCacheable: Bool { completion != nil && pieces.count == 1 && headerPiece == 0 }

    /// Ends the lead-in download after its overlap with the later stretch; the whole song is on the phone.
    private func stopLeadIn() {
        endDownload()
        reportEnd()
        decodeAvailable()
        condition.broadcast()
    }

    private func receive(property: AudioFileStreamPropertyID, from stream: AudioFileStreamID) {
        guard failure == nil else { return }
        switch property {
        case kAudioFileStreamProperty_DataFormat:
            configureFormat(from: stream)
        case kAudioFileStreamProperty_MagicCookieData:
            readMagicCookie(from: stream)
        case kAudioFileStreamProperty_PacketTableInfo:
            readPacketTable(from: stream)
        case kAudioFileStreamProperty_ReadyToProducePackets:
            configureFormat(from: stream)
            readMagicCookie(from: stream)
            readPacketTable(from: stream)
        default:
            break
        }
    }

    private func configureFormat(from stream: AudioFileStreamID) {
        guard let index = pieces.indices.last, pieces[index].inputFormat == nil, failure == nil else { return }
        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &description)
        if status == kAudioFileStreamError_DataUnavailable { return }
        guard status == noErr else {
            fail(.property(status))
            return
        }
        guard description.mSampleRate > 0, description.mSampleRate.isFinite,
            description.mChannelsPerFrame > 0, description.mFormatID != kAudioFormatLinearPCM,
            let input = AVAudioFormat(streamDescription: &description),
            let output = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: description.mSampleRate,
                channels: description.mChannelsPerFrame, interleaved: false
            )
        else {
            fail(.property(kAudioFormatUnsupportedDataFormatError))
            return
        }
        if let outputFormat,
            outputFormat.sampleRate != output.sampleRate || outputFormat.channelCount != output.channelCount
        {
            fail(.property(kAudioFormatUnsupportedDataFormatError))
            return
        }
        let capacity = output.sampleRate * 30
        guard capacity < Double(Int.max), AVAudioConverter(from: input, to: output) != nil else {
            fail(.property(kAudioFormatUnsupportedDataFormatError))
            return
        }
        let frame = (pieces[index].time * output.sampleRate).rounded()
        guard frame.isFinite, frame < Double(AVAudioFramePosition.max) else {
            fail(.invalidPosition)
            return
        }
        if outputFormat == nil {
            outputFormat = output
            bufferLimit = max(remainderFrames + 8192, Int(capacity))
        }
        let target = pieces[index].frame ?? AVAudioFramePosition(frame)
        if pieces[index].frame == nil {
            pieces[index].frame = target
            nextFrame = target
        }
        pieces[index].inputFormat = input
        pieces[index].startFrame = target
        // A server that takes whole seconds starts at the one before; the audio up to the start asked for is dropped,
        // where it used to play and leave the lyrics up to a second behind.
        let answered =
            startsAtWholeSeconds
            ? min(target, AVAudioFramePosition(pieces[index].time.rounded(.down) * output.sampleRate))
            : target
        pieces[index].origin = pieces[index].discards ? 0 : answered
        condition.broadcast()
    }

    private func readMagicCookie(from stream: AudioFileStreamID) {
        guard let index = pieces.indices.last else { return }
        var size: UInt32 = 0
        guard AudioFileStreamGetPropertyInfo(stream, kAudioFileStreamProperty_MagicCookieData, &size, nil) == noErr,
            size > 0
        else { return }
        var cookie = Data(count: Int(size))
        let status = cookie.withUnsafeMutableBytes {
            AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_MagicCookieData, &size, $0.baseAddress!)
        }
        guard status == noErr else { return }
        pieces[index].magicCookie = cookie
    }

    private func readPacketTable(from stream: AudioFileStreamID) {
        guard let index = pieces.indices.last, !pieces[index].hasPacketTable else { return }
        var table = AudioFilePacketTableInfo()
        var size = UInt32(MemoryLayout<AudioFilePacketTableInfo>.size)
        guard AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_PacketTableInfo, &size, &table) == noErr,
            table.mPrimingFrames >= 0, table.mRemainderFrames >= 0
        else { return }
        pieces[index].hasPacketTable = true
        pieces[index].primingFrames = Int(table.mPrimingFrames)
        pieces[index].remainderFrames = Int(table.mRemainderFrames)
        if !decodesSpare, decodePiece == index, converter != nil { remainderFrames = Int(table.mRemainderFrames) }
        // Leave room to make progress even when a stream declares unusually long padding.
        bufferLimit = max(bufferLimit, Int(table.mRemainderFrames) + 8192)
    }

    private func receive(
        data: UnsafeRawPointer,
        byteCount: UInt32,
        packetCount: UInt32,
        descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?
    ) {
        guard failure == nil, packetCount > 0, let piece = pieces.indices.last, let store else { return }
        guard let inputFormat = pieces[piece].inputFormat else {
            fail(.property(kAudioFormatUnsupportedDataFormatError))
            return
        }
        let count = Int(packetCount)
        let constantSize = Int(inputFormat.streamDescription.pointee.mBytesPerPacket)
        let framesPerPacket = AVAudioFramePosition(inputFormat.streamDescription.pointee.mFramesPerPacket)
        var maximumSize = constantSize
        var frames: AVAudioFramePosition = 0
        if let descriptions {
            for index in 0..<count {
                let packet = descriptions[index]
                guard packet.mStartOffset >= 0, packet.mStartOffset <= Int64(byteCount),
                    packet.mDataByteSize > 0,
                    Int64(packet.mDataByteSize) <= Int64(byteCount) - packet.mStartOffset
                else {
                    fail(.parse(kAudioFileStreamError_InvalidPacketOffset))
                    return
                }
                maximumSize = max(maximumSize, Int(packet.mDataByteSize))
                let packetFrames =
                    packet.mVariableFramesInPacket > 0
                    ? AVAudioFramePosition(packet.mVariableFramesInPacket) : framesPerPacket
                let sum = frames.addingReportingOverflow(packetFrames)
                guard packetFrames > 0, !sum.overflow else {
                    fail(.parse(kAudioFileStreamError_InvalidPacketOffset))
                    return
                }
                frames = sum.partialValue
            }
        } else if constantSize == 0 || count != Int(byteCount) / constantSize || Int(byteCount) % constantSize != 0 {
            fail(.parse(kAudioFileStreamError_InvalidPacketOffset))
            return
        } else {
            let product = framesPerPacket.multipliedReportingOverflow(by: AVAudioFramePosition(count))
            guard !product.overflow else {
                fail(.parse(kAudioFileStreamError_InvalidPacketOffset))
                return
            }
            frames = product.partialValue
        }
        // Positions in the song come from counting packets, so each must say how long it is.
        guard maximumSize > 0, maximumSize <= Int(UInt32.max) / count, frames > 0 else {
            fail(.parse(kAudioFileStreamError_InvalidPacketOffset))
            return
        }
        let encodedFrames = pieces[piece].encodedFrames.addingReportingOverflow(frames)
        guard !encodedFrames.overflow else {
            fail(.parse(kAudioFileStreamError_InvalidPacketOffset))
            return
        }
        let buffer = AVAudioCompressedBuffer(
            format: inputFormat, packetCapacity: packetCount, maximumPacketSize: maximumSize)
        guard packetCount <= buffer.packetCapacity, count * maximumSize <= Int(buffer.byteCapacity) else {
            decodeFailed(.decode("The audio exceeds its packet buffer"))
            return
        }
        var offset = 0
        for index in 0..<count {
            var packet =
                descriptions?[index]
                ?? AudioStreamPacketDescription(
                    mStartOffset: Int64(index * constantSize), mVariableFramesInPacket: 0,
                    mDataByteSize: UInt32(constantSize)
                )
            let size = Int(packet.mDataByteSize)
            buffer.data.advanced(by: offset).copyMemory(
                from: data.advanced(by: Int(packet.mStartOffset)), byteCount: size)
            packet.mStartOffset = Int64(offset)
            buffer.packetDescriptions?[index] = packet
            offset += size
        }
        buffer.byteLength = UInt32(offset)
        buffer.packetCount = packetCount
        do {
            if let header = headerBytes {
                // The stretch's first packet shows where the response's own header ends.
                headerBytes = nil
                let first = Data(
                    bytes: buffer.data, count: Int(buffer.packetDescriptions?[0].mDataByteSize ?? UInt32(constantSize)))
                if let range = header.range(of: first) {
                    try store.writeHeader(header[..<range.lowerBound])
                    headerPiece = piece
                }
            }
            // The socket keeps draining into the store whatever the PCM buffer holds.
            try store.append(buffer, encodedStart: pieces[piece].encodedFrames)
        } catch {
            // Asking for the rest again can't help a full iPhone.
            if StreamCache.isStorageFull(error) {
                fail(.storageFull)
            } else {
                decodeFailed((error as? Failure) ?? .decode("Could not keep the downloaded audio"))
            }
            return
        }
        pieces[piece].encodedFrames = encodedFrames.partialValue
        pieces[piece].endRun = store.runs.count
    }

    private func decodeAvailable() {
        guard !decodingScheduled, failure == nil, unreadable == nil, outputFormat != nil, bufferedFrames < bufferLimit
        else { return }
        decodingScheduled = true
        let run = decodingRun
        decodingQueue.async { [weak self] in self?.decodeStored(run: run) }
    }

    // Runs on `decodingQueue`; conversion itself runs without holding `condition`.
    private func decodeStored(run: UInt64) {
        condition.lock()
        defer {
            if run == decodingRun {
                decodingScheduled = false
                surfaceDownloadFailure()
                condition.broadcast()
            }
            condition.unlock()
        }
        guard run == decodingRun, failure == nil, let outputFormat else { return }
        var emptyFlushes = 0
        while failure == nil, unreadable == nil, bufferedFrames < bufferLimit, let store = decodedStore {
            if continuePastLeadIn() {
                emptyFlushes = 0
                continue
            }
            if converterEnded {
                // A finished piece hands over to the next one once the download has begun it.
                guard decodePiece + 1 < decodedPieces.count else {
                    if !songEnded, continueInOtherStretch() {
                        emptyFlushes = 0
                        continue
                    }
                    return
                }
                decodePiece += 1
                converterEnded = false
                // The previous piece's audio is final; only the new piece's padding is held back.
                remainderFrames = 0
                emptyFlushes = 0
            }
            guard let converter = converter ?? startDecodingPiece() else {
                if converterEnded { continue }
                return
            }
            let capacity = AVAudioFrameCount(min(8192, bufferLimit - bufferedFrames))
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                decodeFailed(.decode("Could not allocate PCM buffer"))
                return
            }
            guard let inputs = converterInputs else { return }
            let pieceIndex = decodePiece
            let piece = decodedPieces[pieceIndex]
            let cookie = piece.magicCookie
            if cookie != converterCookie {
                converter.magicCookie = cookie
                converterCookie = cookie
            }
            var suppliedInput = false
            var storeFailed = false
            conversionID &+= 1
            startConversionDeadline()
            condition.unlock()
            let result = inputs.withBuffers { retain in
                conversion.convert(converter, output) { _, inputStatus in
                    self.condition.lock()
                    defer { self.condition.unlock() }
                    guard self.failure == nil, self.converter === converter, self.decodedStore === store,
                        self.decodePiece == pieceIndex
                    else {
                        inputStatus.pointee = .noDataNow
                        return nil
                    }
                    // The parser may append while conversion runs; this call uses only its starting snapshot.
                    guard self.decodeRun < piece.endRun, let format = piece.inputFormat else {
                        inputStatus.pointee = piece.ended ? .endOfStream : .noDataNow
                        return nil
                    }
                    do {
                        let buffer = try store.packets(at: self.decodeRun, from: self.decodePacket, format: format)
                        retain(buffer)
                        self.decodeRun += 1
                        self.decodePacket = 0
                        suppliedInput = true
                        inputStatus.pointee = .haveData
                        return buffer
                    } catch {
                        storeFailed = true
                        inputStatus.pointee = .noDataNow
                        return nil
                    }
                }
            }
            condition.lock()
            // Given up on while it ran: another converter has already gone on from the audio's end.
            guard run == decodingRun else {
                conversion.stuck.returned()
                return
            }
            conversionDeadline = nil
            guard failure == nil else { return }
            // A seek can replace the converter while the old call finishes. Its output belongs
            // only to that converter's position, even when both stretches use the same format.
            guard self.converter === converter else {
                emptyFlushes = 0
                continue
            }
            let status = result.status
            guard !storeFailed else {
                decodeFailed(.decode("Could not read the downloaded audio"))
                return
            }
            guard status != .error else {
                conversionFailed(.decode(result.error?.localizedDescription ?? "Audio conversion failed"))
                emptyFlushes = 0
                continue
            }
            let skipped = Int(min(framesToSkip, AVAudioFramePosition(output.frameLength)))
            framesToSkip -= AVAudioFramePosition(skipped)
            var kept = Int(output.frameLength) - skipped
            if kept > 0, failedConversion != nil {
                passUnreadable(upTo: convertedTo)
                guard unreadable == nil else { return }
            }
            if let join = leadInJoin {
                let remaining = max(0, join - nextFrame - AVAudioFramePosition(bufferedFrames))
                kept = Int(min(AVAudioFramePosition(kept), remaining))
            }
            if kept > 0 {
                output.frameLength = AVAudioFrameCount(skipped + kept)
                chunks.append(PCMChunk(buffer: output, offset: skipped))
                bufferedFrames += kept
                convertedTo += AVAudioFramePosition(kept)
                hasAudio = hasAudio || bufferedFrames > remainderFrames
                positionReady = positionReady || bufferedFrames > remainderFrames
                condition.broadcast()
            }
            if continuePastLeadIn() {
                emptyFlushes = 0
                continue
            }
            switch status {
            case .endOfStream:
                pieceDecoded()
            case .inputRanDry:
                if !decodedPieces[decodePiece].ended {
                    if decodeRun < decodedPieces[decodePiece].endRun { continue }
                    return
                }
                // There will be no more network callbacks to wake a reader after the piece ends.
                // Flush until the converter ends, or fail rather than wait indefinitely.
                emptyFlushes = output.frameLength == 0 && !suppliedInput ? emptyFlushes + 1 : 0
                if emptyFlushes >= 4 {
                    conversionFailed(.decode("Audio conversion did not finish at the end of the stream"))
                    emptyFlushes = 0
                }
            case .haveData:
                if output.frameLength == 0, !suppliedInput {
                    conversionFailed(.decode("Audio conversion made no progress"))
                    emptyFlushes = 0
                }
            case .error:
                return
            @unknown default:
                decodeFailed(.decode("Unknown audio conversion status"))
                return
            }
        }
    }

    /// Opens the converter at the decoding position once the download has stored packets there.
    private func startDecodingPiece() -> AVAudioConverter? {
        guard let outputFormat, let store = decodedStore else { return nil }
        let piece = decodedPieces[decodePiece]
        guard piece.endRun > piece.firstRun, let input = piece.inputFormat else {
            // A response that ended without packets has nothing to decode.
            if piece.ended, piece.endRun == piece.firstRun { pieceDecoded() }
            return nil
        }
        let target = decodeFrom ?? piece.startFrame
        let encoded = target - piece.origin + AVAudioFramePosition(piece.primingFrames)
        // An MP3 frame can borrow bits from the two before it, so decoding starts that much earlier.
        let packetFrames = max(1, AVAudioFramePosition(input.streamDescription.pointee.mFramesPerPacket))
        let start = max(0, encoded - 2 * packetFrames)
        guard piece.encodedFrames > start || piece.ended else { return nil }
        guard let converter = AVAudioConverter(from: input, to: outputFormat) else {
            decodeFailed(.property(kAudioFormatUnsupportedDataFormatError))
            return nil
        }
        // Converter priming is separate from the file's encoder delay and padding.
        converter.primeMethod = .normal
        converter.magicCookie = piece.magicCookie
        converterCookie = piece.magicCookie
        decodeRun = store.run(containing: start, in: piece.firstRun..<piece.endRun)
        var first = (index: 0, start: store.runs[decodeRun].encodedStart)
        if let failedConversion, target > failedConversion.frame {
            // The run as a whole would bring the packet back that no converter can read.
            first = store.packet(containing: start, inRun: decodeRun, packetFrames: packetFrames)
        }
        decodePacket = first.index
        framesToSkip = max(0, encoded - first.start)
        remainderFrames = piece.remainderFrames
        decodeFrom = nil
        convertedTo = target
        self.converter = converter
        converterInputs = ProgressiveConverterInputs()
        return converter
    }

    private func pieceDecoded() {
        converter = nil
        converterInputs = nil
        converterEnded = true
        if let failed = failedConversion, let end = decodedPieces[decodePiece].playableEnd {
            if decodedPieces[decodePiece].reachedEnd {
                failedConversion = nil
                // Only the padding that was decoded can be trimmed from the audio.
                remainderFrames = min(remainderFrames, Int(max(0, failed.frame - end)))
            } else {
                passUnreadable(upTo: end)
            }
        }
        if decodedPieces[decodePiece].reachedEnd { trimRemainder() }
        hasAudio = hasAudio || bufferedFrames > 0
        positionReady = positionReady || bufferedFrames > 0
        condition.broadcast()
    }

    private func drain(into output: AVAudioPCMBuffer, offset: Int, count: Int) {
        var copied = 0
        while copied < count {
            let chunk = chunks[chunkHead]
            let frames = min(count - copied, Int(chunk.buffer.frameLength) - chunk.offset)
            for channel in 0..<Int(output.format.channelCount) {
                output.floatChannelData![channel].advanced(by: offset + copied).update(
                    from: chunk.buffer.floatChannelData![channel].advanced(by: chunk.offset), count: frames
                )
            }
            chunks[chunkHead].offset += frames
            bufferedFrames -= frames
            copied += frames
            if chunks[chunkHead].offset == Int(chunk.buffer.frameLength) { chunkHead += 1 }
        }
        if chunkHead > 0 {
            chunks.removeFirst(chunkHead)
            chunkHead = 0
        }
    }

    private func trimRemainder() {
        var remaining = min(remainderFrames, bufferedFrames)
        while remaining > 0, let chunk = chunks.last {
            let count = min(remaining, Int(chunk.buffer.frameLength) - chunk.offset)
            chunk.buffer.frameLength -= AVAudioFrameCount(count)
            remaining -= count
            bufferedFrames -= count
            if Int(chunk.buffer.frameLength) == chunk.offset { chunks.removeLast() }
        }
    }
}

extension ProgressiveStream: URLSessionDataDelegate {
    #if DEBUG
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        FullNetworkLog.record(metrics, source: .stream)
    }
    #endif

    /// Lets through a server whose certificate the listener chose to trust, and leaves every other to iOS
    /// (`ServerTrust`).
    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task redirected: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        condition.lock()
        defer { condition.unlock() }
        guard redirected === task, failure == nil else {
            completionHandler(nil)
            return
        }
        do {
            guard let url = request.url else { throw URLError(.badURL) }
            try validateURL(url)
            // A redirect that leaves the server's host goes on without the account's headers.
            completionHandler(
                RedirectHeaders.request(
                    request, from: redirected.originalRequest?.url ?? self.url, withholding: headers.keys
                ))
        } catch {
            terminalFailure(.network(error.localizedDescription), reason: "reset")
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        condition.lock()
        defer { condition.unlock() }
        guard dataTask === task, failure == nil else {
            completionHandler(.cancel)
            return
        }
        do {
            guard let url = response.url else { throw URLError(.badURL) }
            try validateURL(url)
        } catch {
            terminalFailure(.network(error.localizedDescription), reason: "reset")
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            fail(.network("The stream response is not HTTP"))
            completionHandler(.cancel)
            return
        }
        StreamDiagnostics.recordPlaybackRequest(http, standIn: standIn)
        message = nil
        if StreamResponse.isWebPage(http) {
            log(event: "status", reason: "page")
            endResponse(error: .network("The stream response is a web page"), reason: "reset")
            completionHandler(.cancel)
            return
        }
        if StreamResponse.isMessage(http) {
            message = Data()
            completionHandler(.allow)
            return
        }
        if responseBytes > 0 {
            // A transparent GET retry starts this transcode over within the same task.
            log(event: "replay", reason: "reset")
            endResponse(error: .network("The audio stream restarted"), reason: "reset")
            completionHandler(.cancel)
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            // Written down on its own: the retry that follows is logged as a reset, like a dropped connection.
            log(event: "status", reason: "http-\(http.statusCode)")
            if StreamResponse.saysUnplayable(http) {
                fail(.unplayable)
                completionHandler(.cancel)
                return
            }
            refused(status: http.statusCode)
            completionHandler(.cancel)
            return
        }
        // Chunked transcodes have no fixed length. One that declares its length may be the whole song again.
        if http.statusCode == 200, let index = pieces.indices.last,
            http.value(forHTTPHeaderField: "Transfer-Encoding")?.lowercased().contains("chunked") != true,
            let value = http.value(forHTTPHeaderField: "Content-Length"),
            let length = Int64(value), length > 0
        {
            let acceptsRanges =
                http.value(forHTTPHeaderField: "Accept-Ranges")?
                .lowercased().split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "bytes" }
                == true
            let time = pieces[index].time
            if time > 0, !pieces[index].discards,
                Self.answersFromTheStart(
                    length: length, time: time, statedStart: StreamResponse.statedStart(http),
                    acceptsRanges: acceptsRanges, fullFileLength: fullFileLength,
                    bitrate: Self.requestedBitrate(in: url), duration: expectedDuration)
            {
                ignoresStartTime = true
                pieces[index].discards = true
                StreamDiagnostics.recordOffsetFallback(
                    songID: songID, position: time, reason: acceptsRanges ? "byte-ranges" : "matching-length"
                )
            }
            if time == 0 || pieces[index].discards { fullFileLength = length }
            offsetMemory.record(fullFileLength: fullFileLength, ignoresStartTime: ignoresStartTime)
        }
        // A declared size (decoded bytes only arrive as sent) tells when the response is over.
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
        if http.expectedContentLength > 0, encoding == nil || encoding == "identity",
            http.value(forHTTPHeaderField: "Transfer-Encoding")?.lowercased().contains("chunked") != true
        {
            responseLength = http.expectedContentLength
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var report: URL??
        defer { deliver(report) }
        condition.lock()
        defer { condition.unlock() }
        guard dataTask === task, failure == nil else { return }
        if message != nil {
            StreamResponse.append(data, to: &message)
            return
        }
        report = receive(responseBytes: data)
    }

    func urlSession(_ session: URLSession, task finished: URLSessionTask, didCompleteWithError error: Error?) {
        // A clean end means the rest of the song is on the phone; tell the handler after the unlock below.
        var report: URL??
        defer { deliver(report) }
        condition.lock()
        defer { condition.unlock() }
        guard finished === task, failure == nil else { return }
        if let error {
            endResponse(error: .network(error.localizedDescription), reason: "reset")
            return
        }
        if let message {
            let status = StreamResponse.status(ofMessage: message)
            log(event: "status", reason: "message-\(status)")
            self.message = nil
            refused(status: status)
            return
        }
        report = completeResponse()
    }

    // Call with `condition` locked.
    private func refused(status: Int) {
        serverErrorStatus = status
        if status == 408 || status == 429 || (500...599).contains(status) {
            endResponse(error: .httpStatus(status), reason: "reset")
        } else {
            fail(.httpStatus(status))
        }
    }

    /// Bytes from the adopted download, in order.
    fileprivate func feedReceived(_ data: Data, from feed: CacheFeed) {
        var report: URL??
        defer { deliver(report) }
        condition.lock()
        defer { condition.unlock() }
        guard self.feed === feed, failure == nil else { return }
        report = receive(responseBytes: data)
    }

    /// The adopted download has every byte, or has failed; a failure reconnects with a request of our own.
    fileprivate func feedFinished(_ error: (any Error)?, from feed: CacheFeed) {
        var report: URL??
        defer { deliver(report) }
        condition.lock()
        defer { condition.unlock() }
        guard self.feed === feed, failure == nil else { return }
        if let error {
            endResponse(error: .network(String(describing: error)), reason: "reset")
            return
        }
        // The cache hands the server's own file to the song cache itself.
        reportedFile = true
        reportedEnd = true
        report = completeResponse()
    }

    // Call with `condition` locked.
    private func receive(responseBytes data: Data) -> URL?? {
        guard let parser else { return nil }
        receivedBytes += Int64(data.count)
        responseBytes += Int64(data.count)
        lastDataAt = clock.now()
        if responseStartedAt == nil { responseStartedAt = lastDataAt }
        headerBytes?.append(data)
        let status = data.withUnsafeBytes {
            AudioFileStreamParseBytes(parser, UInt32($0.count), $0.baseAddress, [])
        }
        guard status == noErr else {
            fail(.parse(status))
            return nil
        }
        if reconnectPolicy.attempts > 0, pieces.last?.hasAudio == true {
            // A reconnect that brings the song further proves the connection works again, so a later drop gets the full
            // set of reconnects. A long conversion on a line that dropped now and then failed at the fourth drop.
            bytesSinceReconnect += Int64(data.count)
            if bytesSinceReconnect >= Self.refundBytes { reconnectPolicy.refund() }
        }
        // A megabyte without a packet is no header to keep; the song still plays, it just isn't cached.
        if (headerBytes?.count ?? 0) > 1 << 20 { headerBytes = nil }
        if !downloadEnded, !leadInIsCacheable, let stop = leadInStop, let end = pieces.last?.endFrame, end >= stop {
            stopLeadIn()
            return nil
        }
        if let responseLength, responseBytes >= responseLength {
            // Every byte the response declared is in: it's over, even if the server leaves it open.
            return completeResponse()
        }
        decodeAvailable()
        condition.broadcast()
        return nil
    }

    // Call with `condition` locked when a response has ended cleanly: the parser gives up what it
    // holds, and the piece ends, at the song's end unless it came early.
    private func completeResponse() -> URL?? {
        if let parser {
            let status = AudioFileStreamParseBytes(parser, 0, nil, [])
            // An empty answer where a short response stopped has nothing to parse; it ends the song cleanly.
            guard status == noErr || answersShortEnd else {
                fail(hasAudio ? .parse(status) : .noAudio)
                return nil
            }
            readPacketTable(from: parser)
        }
        endResponse(error: nil, reason: "EOF")
        if needsLeadIn {
            startLeadIn()
            return nil
        }
        return takeCompletion()
    }

    // Call with `condition` unlocked.
    private func deliver(_ report: URL??) {
        guard let report else { return }
        completion?(report)
        if report != nil { finishHandover() }
    }
}
