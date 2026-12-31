import Foundation
import SongbirdModels
import Synchronization

// Keeps elapsed time and scheduled work on the same time source.
struct StreamClock: Sendable {
    var now: @Sendable () -> TimeInterval
    var schedule: @Sendable (TimeInterval, DispatchQueue, DispatchWorkItem) -> Void
    var observeAdvances: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil

    static let live = StreamClock(
        now: { ProcessInfo.processInfo.systemUptime },
        schedule: { delay, queue, work in
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    )
}

/// The source a song plays from while another one opens for it. Nobody waits in silence then, and a server tries the
/// chosen service first and then others, each for some seconds: the one that opens has a minute, until the song goes on
/// from it.
final class StreamStandIn: Sendable {
    static let patience: TimeInterval = 60

    private struct State {
        var isPlaying = true
        var request: (id: String, songID: String)?
    }

    private let state = Mutex(State())

    /// The song went over to the source that was opening, or that one was given up.
    func end(isReplaced: Bool) {
        let request = state.withLock { state in
            defer { state = State(isPlaying: false) }
            return state.request
        }
        if isReplaced, let request { AllstarrPlaybackRequests.record(request.id, songID: request.songID) }
    }

    /// Holds the request of the stream that is opening, which isn't the song's until it is heard. Returns false for one
    /// that is.
    func holdsRequest(_ id: String, songID: String) -> Bool {
        state.withLock { state in
            if state.isPlaying { state.request = (id, songID) }
            return state.isPlaying
        }
    }

    func startupTimeout(insteadOf ordinary: TimeInterval) -> TimeInterval {
        state.withLock { $0.isPlaying } ? max(ordinary, Self.patience) : ordinary
    }
}

struct StreamPlaybackContext: Sendable {
    let songID: String
    let duration: TimeInterval?
    /// What is heard while this stream opens, if anything is.
    var standIn: StreamStandIn? = nil

    /// How long a song that is waited for may take to start.
    var startupTimeout: TimeInterval { songID.hasPrefix("ext-") ? 20 : 15 }
}

struct StreamReconnectPolicy: Sendable {
    var delays: [TimeInterval] = [1, 2, 4]
    var stallTimeout: TimeInterval = 8
    /// New bytes a reconnected download must bring before every reconnect is available again. Without it a long
    /// song on a flaky connection failed at its fourth drop, however much each reconnect had brought.
    var refundBytes: Int64 = 1_048_576
    private(set) var attempts = 0

    init(delays: [TimeInterval] = [1, 2, 4], stallTimeout: TimeInterval = 8, refundBytes: Int64 = 1_048_576) {
        self.delays = delays
        self.stallTimeout = stallTimeout
        self.refundBytes = refundBytes
    }

    mutating func nextDelay() -> TimeInterval? {
        guard attempts < delays.count else { return nil }
        let delay = delays[attempts]
        attempts += 1
        return delay
    }

    /// Makes every reconnect available again once a reconnected download has shown the connection works.
    mutating func refund() {
        attempts = 0
    }
}

enum StreamDiagnostics {
    private static let logger = AppLog("stream")

    static func songID(from url: URL) -> String {
        namedSongID(in: url) ?? url.lastPathComponent
    }

    /// The song an address names, or nil for one that names none, as a signed link to a song's audio: that ends in the
    /// link's token.
    private static func namedSongID(in url: URL) -> String? {
        let path =
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath
            .split(separator: "/").map(String.init) ?? []
        // /Audio/{id}/stream and /Items/{id}/Download both name the song.
        if let marker = path.lastIndex(where: { $0 == "Audio" || $0 == "Items" }), path.indices.contains(marker + 1) {
            return path[marker + 1].removingPercentEncoding ?? path[marker + 1]
        }
        return nil
    }

    /// Keeps allstarr's playback request id from a stream response, error answers included, for problem reports.
    static func recordPlaybackRequest(
        _ response: HTTPURLResponse, ofFile isFile: Bool = false, standIn: StreamStandIn? = nil
    ) {
        guard let value = response.value(forHTTPHeaderField: "X-Allstarr-Playback-Request"),
            let songID = response.url.flatMap(namedSongID)
        else { return }
        let isOpening = standIn?.holdsRequest(value, songID: songID) == true
        AllstarrPlaybackRequests.record(value, songID: songID, as: isFile ? .file : isOpening ? .opening : .stream)
    }

    static func record(
        songID: String, route: String, event: String, bytes: Int64, elapsed: TimeInterval,
        reason: String, attempt: Int, position: TimeInterval = 0
    ) {
        logger.error(
            "song=\(songID) route=\(route) event=\(event) bytes=\(bytes) elapsed=\(elapsed) reason=\(reason) attempt=\(attempt) position=\(position)"
        )
    }

    static func recordStartupRetry(
        songID: String, route: String, reason: String, decision: String, attempt: Int,
        delay: TimeInterval = 0, remaining: TimeInterval
    ) {
        logger.error(
            "song=\(songID) route=\(route) event=retry-decision phase=pre-audio reason=\(reason) decision=\(decision) attempt=\(attempt) delay=\(delay) remaining=\(max(0, remaining))"
        )
    }

    static func recordRequest(songID: String, route: String, offset: Int64, attempt: Int, reason: String = "request") {
        logger.notice(
            "song=\(songID) route=\(route) event=request offset=\(offset) attempt=\(attempt) reason=\(reason)"
        )
    }
}

/// The latest allstarr playback request per song (from `X-Allstarr-Playback-Request` on stream responses), so a problem
/// report about a song can carry the server's trace of how it was played.
public enum AllstarrPlaybackRequests {
    /// What a request brought: the stream that is heard, the song's whole file, or a stream that opens while the song
    /// plays from another one.
    enum Kind { case stream, file, opening }

    /// The song's last stream, and the whole file that has come since then, if one has. A download can end while its
    /// song streams, from another service than the one that is heard.
    private struct Requests {
        var stream: String?
        var file: String?
        var latest: String?
    }

    private static let requests = Mutex<[String: Requests]>([:])

    /// Posted, with the song's id as its object, when a song's stream or file answers with a request id it didn't have.
    public static let didRecord = Notification.Name("AllstarrPlaybackRequests.didRecord")

    /// Notes the id a whole file came with that wasn't played as a stream: a song loaded ahead, or a download.
    public static func note(_ response: URLResponse?) {
        guard let response = response as? HTTPURLResponse else { return }
        StreamDiagnostics.recordPlaybackRequest(response, ofFile: true)
    }

    static func record(_ value: String, songID: String, as kind: Kind = .stream) {
        let id = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard id.count == 32, id.allSatisfy(\.isHexDigit) else { return }
        let isNew = requests.withLock { requests in
            if requests.count > 200 { requests.removeAll() }
            var song = requests[songID] ?? Requests()
            defer { requests[songID] = song }
            song.latest = id
            switch kind {
            case .stream where song.stream != id:
                song.stream = id
                song.file = nil
            case .file where song.file != id:
                song.file = id
            default: return false
            }
            return true
        }
        if isNew { NotificationCenter.default.post(name: didRecord, object: songID) }
    }

    /// The song's latest request id, whatever it brought, hyphenated as the report contract's GUID (8-4-4-4-12).
    public static func latest(for songID: String) -> String? {
        requests.withLock { $0[songID]?.latest }.map(hyphenated)
    }

    /// The request id of the song's last stream, whatever file has come since.
    public static func latestStream(for songID: String) -> String? {
        requests.withLock { $0[songID]?.stream }.map(hyphenated)
    }

    /// The request id of the song's whole file, when that has come since its last stream.
    public static func latestFile(for songID: String) -> String? {
        requests.withLock { $0[songID]?.file }.map(hyphenated)
    }

    private static func hyphenated(_ id: String) -> String {
        let characters = Array(id)
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(characters[$0]) }.joined(separator: "-")
    }
}

/// Downloads one audio stream into a sparse cache file and serves blocking reads from it.
///
/// The decoder reads on its own thread and may ask for any offset: the parser of an M4A file
/// jumps to the `moov` atom, and seeking jumps ahead in the song. A read that lands far from the
/// running download restarts it there with an HTTP `Range` request, so seeking never waits for
/// the bytes in between. Once a download reaches the end, or runs into bytes already here, the
/// gaps it skipped download one after another, so the whole file ends up on the phone.
/// Only one request is ever running, and a response that has brought every byte it covers is over
/// at once, even when the server leaves its connection open.
// `condition` guards the cache file, download state and waiting readers.
public final class StreamCache: NSObject, @unchecked Sendable, StreamNetworkChangeObserving {
    private final class TransportValidator: NSObject {
        let validate: @Sendable (URL) throws -> Void

        init(_ validate: @escaping @Sendable (URL) throws -> Void) { self.validate = validate }
    }

    private final class PlaybackContext: NSObject {
        let value: StreamPlaybackContext

        init(_ value: StreamPlaybackContext) { self.value = value }
    }

    private final class ReconnectRequest: NSObject {
        let update: @Sendable (URLRequest) throws -> URLRequest

        init(_ update: @escaping @Sendable (URLRequest) throws -> URLRequest) { self.update = update }
    }

    private final class CompletionHandler: NSObject {
        let completed: @Sendable (URL?) -> Void

        init(_ completed: @escaping @Sendable (URL?) -> Void) { self.completed = completed }
    }

    private final class Head: NSObject {
        let value: StreamHead

        init(_ value: StreamHead) { self.value = value }
    }

    // The decoding thread owns this binding; each session captures its immutable validator.
    private static let headKey = "PlaybackEngine.streamHead"
    private static let transportValidatorKey = "PlaybackEngine.transportValidator"
    private static let playbackContextKey = "PlaybackEngine.playbackContext"
    private static let reconnectRequestKey = "PlaybackEngine.reconnectRequest"
    private static let completionKey = "PlaybackEngine.streamCompletion"

    static var currentCompletion: (@Sendable (URL?) -> Void)? {
        (Thread.current.threadDictionary[completionKey] as? CompletionHandler)?.completed
    }

    /// Hears, on a network queue, when a stream opened in `operation` has finished downloading.
    /// An original file, once the gaps a seek skipped have filled in, or a transcode kept whole from
    /// its start, passes its complete file, which stays valid only during the call and may be linked
    /// or copied but not moved. A transcode that keeps no file or arrived in pieces, and an original
    /// whose gaps the server wouldn't fill, pass nil.
    public static func withCompletion<Value>(
        _ completed: @escaping @Sendable (URL?) -> Void, operation: () throws -> Value
    ) rethrows -> Value {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[completionKey]
        dictionary[completionKey] = CompletionHandler(completed)
        defer {
            if let previous {
                dictionary[completionKey] = previous
            } else {
                dictionary.removeObject(forKey: completionKey)
            }
        }
        return try operation()
    }

    static var currentHead: StreamHead? {
        (Thread.current.threadDictionary[headKey] as? Head)?.value
    }

    /// Starts a download opened in `operation` from the file's first bytes, fetched ahead (`StreamHeads`), so they
    /// play at once while the rest is asked for. An answer that shows the file isn't the one the head came from
    /// fails the download, and the song plays again without it.
    public static func withHead<Value>(_ head: StreamHead?, operation: () throws -> Value) rethrows -> Value {
        guard let head else { return try operation() }
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[headKey]
        dictionary[headKey] = Head(head)
        defer {
            if let previous { dictionary[headKey] = previous } else { dictionary.removeObject(forKey: headKey) }
        }
        return try operation()
    }

    static var currentReconnectRequest: (@Sendable (URLRequest) throws -> URLRequest)? {
        (Thread.current.threadDictionary[reconnectRequestKey] as? ReconnectRequest)?.update
    }

    /// Captures an address updater for this reader without changing its route or quality on reconnect.
    public static func withReconnectRequest<Value>(
        _ update: @escaping @Sendable (URLRequest) throws -> URLRequest, operation: () throws -> Value
    ) rethrows -> Value {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[reconnectRequestKey]
        dictionary[reconnectRequestKey] = ReconnectRequest(update)
        defer {
            if let previous {
                dictionary[reconnectRequestKey] = previous
            } else {
                dictionary.removeObject(forKey: reconnectRequestKey)
            }
        }
        return try operation()
    }

    static var currentPlaybackContext: StreamPlaybackContext? {
        (Thread.current.threadDictionary[playbackContextKey] as? PlaybackContext)?.value
    }

    static func withPlaybackContext<Value>(
        track: PlayableTrack, standIn: StreamStandIn? = nil, operation: () throws -> Value
    ) rethrows -> Value {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[playbackContextKey]
        dictionary[playbackContextKey] = PlaybackContext(
            StreamPlaybackContext(songID: track.id, duration: track.duration, standIn: standIn))
        defer {
            if let previous {
                dictionary[playbackContextKey] = previous
            } else {
                dictionary.removeObject(forKey: playbackContextKey)
            }
        }
        return try operation()
    }

    static var currentTransportValidation: (@Sendable (URL) throws -> Void)? {
        (Thread.current.threadDictionary[transportValidatorKey] as? TransportValidator)?.validate
    }

    /// Supplies account permissions while opening a source synchronously on its decoding thread.
    public static func withTransportValidation<Value>(
        _ validate: @escaping @Sendable (URL) throws -> Void, operation: () throws -> Value
    ) rethrows -> Value {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[transportValidatorKey]
        dictionary[transportValidatorKey] = TransportValidator(validate)
        defer {
            if let previous {
                dictionary[transportValidatorKey] = previous
            } else {
                dictionary.removeObject(forKey: transportValidatorKey)
            }
        }
        return try operation()
    }

    public enum Failure: Error, Equatable {
        case httpStatus(Int)
        /// The server said no source can play the song, and that waiting won't change it (allstarr's
        /// `X-Allstarr-Playback: unplayable`).
        case unplayable
        case noLength
        case cancelled
        case network(String)

        /// The rest of the file didn't match the head it started from; the song plays again without it.
        public static let headMismatch = Failure.network(StreamCache.headMismatch)

        /// The iPhone has no room for the audio that arrives.
        public static let storageFull = Failure.network(StreamCache.storageFull)
    }

    static let headMismatch = "head"
    static let storageFull = "storage"

    /// What to say of audio that couldn't be written down.
    static func writeFailureReason(_ error: any Error) -> String { isStorageFull(error) ? storageFull : "decode" }

    static func isStorageFull(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) || error.code == Int(EDQUOT) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? any Error).map(isStorageFull) ?? false
    }

    // The decoding thread owns this binding, so a reader reopened there takes over the download.
    private static let sharedKey = "PlaybackEngine.sharedStreamCache"

    private final class SharedCache: NSObject {
        let url: URL
        weak var cache: StreamCache?

        init(url: URL, cache: StreamCache) {
            self.url = url
            self.cache = cache
        }
    }

    /// This address's download, if a reader on this thread still has it open.
    static func shared(for url: URL) -> StreamCache? {
        guard let entry = Thread.current.threadDictionary[sharedKey] as? SharedCache, entry.url == url,
            let cache = entry.cache, cache.isInUse
        else { return nil }
        return cache
    }

    /// Lets a reader reopened on this thread, as after a seek that cut a read short, take this
    /// download over instead of starting again.
    func share() {
        Thread.current.threadDictionary[Self.sharedKey] = SharedCache(url: url, cache: self)
    }

    public let url: URL
    /// When the server supports ranges, a read further than this past the download starts a new request.
    public let jumpDistance: Int64
    public let fileURL: URL
    private let headers: [String: String]
    private let validateURL: @Sendable (URL) throws -> Void
    private let reconnectRequest: (@Sendable (URLRequest) throws -> URLRequest)?
    private let completion: (@Sendable (URL?) -> Void)?
    private let songID: String
    private let ordinaryStartupTimeout: TimeInterval
    private let standIn: StreamStandIn?
    private let clock: StreamClock
    private let networkChanges: StreamNetworkChangeRegistry
    private let condition = NSCondition()
    private let schedulingQueue = DispatchQueue(label: "me.joshpatra.songbird.stream-reconnect")
    private let handle: FileHandle
    private let sessions: StreamSessions
    /// Where this download's network callbacks run, one at a time.
    let callbackQueue: OperationQueue

    // Guarded by `condition`.
    /// The whole file's length the head this download started from said, until an answer confirms it.
    private var headLength: Int64?
    /// The service the head's bytes came from, which the rest must come from too.
    private var headProvider: String?
    /// The service this download's bytes come from, as its latest answer said.
    private var answeredProvider: String?
    private var available = ByteRanges()
    private var contentLength: Int64?
    private var receivedResponse = false
    /// The words of an answer that is a message in place of the song, until it's over and says why.
    private var message: Data?
    private var responseLength: Int64?
    private var failure: Failure?
    private var task: URLSessionDataTask?
    private var writeOffset: Int64 = 0
    private var requestCount = 0
    private var ignoresRanges = false
    private var sequentialReadWaiters = 0
    private var reconnectPolicy: StreamReconnectPolicy
    private var reconnectWork: DispatchWorkItem?
    private var reconnectID: UUID?
    private var watchdogWork: DispatchWorkItem?
    private var startedAt: TimeInterval?
    private var lastActivityAt: TimeInterval = 0
    private var requestedOffset: Int64 = 0
    private var bytesToDiscard: Int64 = 0
    private var receivedByteCount: Int64 = 0
    private var lastRequestAt: TimeInterval?
    /// Requests the server closed within a moment, before any audio: it answered, so the line isn't what's slow.
    private var quickRefusals = 0
    /// Requests the server answered with an error status (5xx, 429): it is reachable, and the song is what failed.
    private var serverErrors = 0
    /// The attempt that just failed was answered with an error status, not dropped: mid-song, a run of them is
    /// the server failing (a restart, a source gone), which a smaller stream won't fix.
    private var failedOnServerStatus = false
    private var answeredWithServerError = false
    // Bytes written since the last reconnect was granted, toward refunding the reconnects.
    private var bytesSinceReconnect: Int64 = 0
    private var reportedFile = false
    private var reportedEnd = false
    // The running request fetches a gap no reader is waiting for, up to `requestEnd`.
    private var isFilling = false
    private var requestEnd: Int64?
    private var fillWork: DispatchWorkItem?
    private var fillID = 0
    private var fillFailures = 0
    private var stoppedFilling = false
    // Where the running response's bytes end, from its Content-Range or length; past it, the
    // response is over whether or not the server closes its connection.
    private var responseEnd: Int64?
    // A progressive decoder that took this download over reads its bytes in order from here.
    private var forward: Forward?
    // The readers and decoders using this download; it closes when the last one goes.
    private var users = 0

    private struct Forward {
        let receive: @Sendable (Data) -> Void
        let finish: @Sendable ((any Error)?) -> Void
        var offset: Int64 = 0
        var finished = false
    }

    /// Creates a cache with a captured account validator, or HTTPS and local HTTP permissions.
    public convenience init(
        url: URL,
        headers: [String: String] = [:],
        directory: URL = FileManager.default.temporaryDirectory,
        configuration: URLSessionConfiguration = .default,
        jumpDistance: Int64 = 512 * 1024,
        validateURL: (@Sendable (URL) throws -> Void)? = nil
    ) throws {
        try self.init(
            url: url, headers: headers, directory: directory, configuration: configuration,
            jumpDistance: jumpDistance, validateURL: validateURL, reconnectPolicy: StreamReconnectPolicy()
        )
    }

    /// `sessions` is the session to share with other streams; without one the download makes its own from
    /// `configuration`.
    init(
        url: URL,
        headers: [String: String] = [:],
        directory: URL = FileManager.default.temporaryDirectory,
        configuration: URLSessionConfiguration = .default,
        sessions: StreamSessions? = nil,
        jumpDistance: Int64 = 512 * 1024,
        validateURL: (@Sendable (URL) throws -> Void)? = nil,
        reconnectPolicy: StreamReconnectPolicy,
        openingTimeout: TimeInterval? = nil,
        clock: StreamClock = .live,
        networkChanges: StreamNetworkChangeRegistry = StreamNetworkChange.registry
    ) throws {
        let validateURL = validateURL ?? Self.currentTransportValidation ?? Self.validateTransportURL
        try validateURL(url)
        let context = Self.currentPlaybackContext
        let songID = context?.songID ?? StreamDiagnostics.songID(from: url)
        self.url = url
        self.headers = headers
        self.validateURL = validateURL
        reconnectRequest = Self.currentReconnectRequest
        completion = Self.currentCompletion
        self.songID = songID
        standIn = context?.standIn
        ordinaryStartupTimeout =
            openingTimeout ?? context?.startupTimeout
            ?? StreamPlaybackContext(songID: songID, duration: nil).startupTimeout
        self.reconnectPolicy = reconnectPolicy
        self.clock = clock
        self.networkChanges = networkChanges
        self.jumpDistance = jumpDistance
        fileURL = directory.appending(path: "stream-\(UUID().uuidString).cache")
        FileManager.default.createFile(atPath: fileURL.path(percentEncoded: false), contents: nil)
        handle = try FileHandle(forUpdating: fileURL)
        self.sessions = sessions ?? StreamSessions(configuration: configuration)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "me.joshpatra.songbird.stream"
        callbackQueue = queue
        super.init()
        if let head = Self.currentHead { start(from: head) }
        networkChanges.register(self)
    }

    // The first bytes of the file, fetched before the song was asked for (`StreamHead`): they read at once, and the
    // download asks only for what follows them.
    private func start(from head: StreamHead) {
        guard !head.bytes.isEmpty, Int64(head.bytes.count) < head.length else { return }
        do {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: head.bytes)
        } catch {
            return
        }
        available.insert(0..<Int64(head.bytes.count))
        contentLength = head.length
        responseLength = head.length
        receivedResponse = true
        headLength = head.length
        headProvider = head.provider
        writeOffset = Int64(head.bytes.count)
    }

    /// Where Allstarr names the streaming service a song's bytes came from. Without its own copy of the song, it may
    /// take a later range from another service, whose bytes differ (Allstarr).
    static let providerHeader = "X-Allstarr-Provider"

    /// Requires HTTPS or a local HTTP address when no account-specific validator is supplied.
    public static func validateTransportURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), url.host(percentEncoded: false) != nil,
            scheme == "https" || scheme == "http"
        else { throw URLError(.badURL) }
        if scheme == "http", !url.isPrivateNetworkAddress {
            throw URLError(.appTransportSecurityRequiresSecureConnection)
        }
    }

    deinit {
        networkChanges.unregister(self)
        try? handle.close()
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Starts downloading from the beginning, or from where a head fetched ahead ends.
    public func start() {
        condition.lock()
        defer { condition.unlock() }
        guard task == nil, reconnectWork == nil, failure == nil, requestCount == 0 else { return }
        let start = available.contiguousCount(from: 0)
        request(from: start, reason: start > 0 ? "after-head" : "request")
    }

    public func cancel() {
        networkChanges.unregister(self)
        condition.lock()
        defer { condition.unlock() }
        failure = .cancelled
        // Whoever took the bytes over cancelled them, so it hears nothing more.
        forward = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectID = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        fillWork?.cancel()
        fillWork = nil
        task?.cancel()
        task = nil
        sessions.finish()
        condition.broadcast()
    }

    /// Total size of the stream, waiting for the response or a sequential download's EOF.
    public func length() throws -> Int64 {
        condition.lock()
        defer { condition.unlock() }
        if task == nil, reconnectWork == nil, contentLength == nil, failure == nil { request(from: 0) }
        while contentLength == nil {
            if let failure { throw failure }
            condition.wait()
        }
        return contentLength!
    }

    // Unlike length(), this waits only for headers, even if EOF later supplies a length.
    func lengthFromResponse() throws -> Int64? {
        condition.lock()
        defer { condition.unlock() }
        if task == nil, reconnectWork == nil, !receivedResponse, failure == nil { request(from: 0) }
        while !receivedResponse {
            if let failure { throw failure }
            condition.wait()
        }
        if let failure { throw failure }
        return responseLength
    }

    /// A reader or decoder starts using this download.
    func attachUser() {
        condition.lock()
        users += 1
        condition.unlock()
    }

    /// A reader or decoder is done with this download; it closes with the last one.
    func detachUser() {
        condition.lock()
        users -= 1
        let unused = users <= 0
        condition.unlock()
        if unused { cancel() }
    }

    /// Whether an opened reader, or a decoder that took the download over, still uses it.
    var isInUse: Bool {
        condition.lock()
        defer { condition.unlock() }
        return failure == nil && users > 0
    }

    /// The decoding thread's cancellation fired. An opening that hasn't handed the download to a
    /// reader yet closes it; once a reader has it, only the waits of the cancelled one end, and the
    /// download carries on for the reader that replaces it.
    func cancellationFired() {
        condition.lock()
        let unused = users == 0
        condition.broadcast()
        condition.unlock()
        if unused { cancel() }
    }

    /// The stream's length in bytes, if a response has said it yet.
    var knownLength: Int64? {
        condition.lock()
        defer { condition.unlock() }
        return contentLength
    }

    /// Hands this download's bytes, in order from the first, to a progressive decoder that takes it
    /// over, so the song needs no second request. Both handlers run on the network queue,
    /// never while the cache is locked: `receive` with each new run of bytes, then `finish` once,
    /// with nil when every byte is in (even if the server leaves the connection open) or the failure
    /// that ended the download. Cancelling the cache stops both.
    func forwardBytes(
        receive: @escaping @Sendable (Data) -> Void, finish: @escaping @Sendable ((any Error)?) -> Void
    ) {
        condition.lock()
        forward = Forward(receive: receive, finish: finish)
        // The decoder ends the download itself, by cancelling it.
        users += 1
        condition.unlock()
        // The bytes already here go first, in turn with the network callbacks that bring more.
        callbackQueue.addOperation { [weak self] in self?.pumpForward() }
    }

    /// Bytes downloaded so far (all ranges).
    public var downloadedCount: Int64 {
        condition.lock()
        defer { condition.unlock() }
        return available.totalCount
    }

    /// The downloaded bytes as fractions of the whole stream, and whether every byte is in.
    var loadedFractions: (ranges: [ClosedRange<Double>], isComplete: Bool) {
        condition.lock()
        defer { condition.unlock() }
        guard let contentLength, contentLength > 0 else { return ([], false) }
        let total = Double(contentLength)
        let ranges = available.ranges.map {
            (Double($0.lowerBound) / total)...(Double(min($0.upperBound, contentLength)) / total)
        }
        return (ranges, available.contiguousCount(from: 0) >= contentLength)
    }

    /// Whether every byte in `range` is already in the cache file.
    public func isCached(_ range: Range<Int64>) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return range.isEmpty || available.contiguousCount(from: range.lowerBound) >= Int64(range.count)
    }

    /// HTTP requests made so far, including seeks and reconnects.
    public var requestsMade: Int {
        condition.lock()
        defer { condition.unlock() }
        return requestCount
    }

    /// Reads waiting for a full download after the server ignored a nonzero range.
    var sequentialReadWaitCount: Int {
        condition.lock()
        defer { condition.unlock() }
        return sequentialReadWaiters
    }

    /// Reads exactly `count` bytes at `offset` (fewer only at the end of the stream), blocking
    /// until they've downloaded. A read on a decoding thread whose cancellation fires ends with
    /// `CancellationError`, leaving the download to whichever reader replaces it.
    public func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
        let interruption = EngineCancellation.current
        condition.lock()
        defer { condition.unlock() }
        while true {
            if failure == .cancelled { throw Failure.cancelled }
            try interruption?.checkCancellation()
            guard let length = contentLength else {
                if let failure { throw failure }
                if task == nil, reconnectWork == nil { request(from: 0) }
                condition.wait()
                continue
            }
            guard offset < length else { return 0 }
            let wanted = min(Int64(count), length - offset)
            if available.contiguousCount(from: offset) >= wanted {
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    let data = try handle.read(upToCount: Int(wanted)) ?? Data()
                    data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
                    return data.count
                } catch {
                    fail(.network("decode"), reason: "decode")
                    throw Failure.network("decode")
                }
            }
            // What's stored still plays after the download failed (a dead zone on cellular): only a read past it
            // stops the song. It used to throw first, and the song stopped minutes before its audio ran out.
            if let failure { throw failure }
            if reconnectWork != nil {
                condition.wait()
                continue
            }
            // The bytes aren't here. Keep waiting if the running download is about to reach
            // them; otherwise restart the download where they start.
            let missingFrom = offset + available.contiguousCount(from: offset)
            let downloadWillReach =
                task != nil && missingFrom >= writeOffset && missingFrom < (runningEnd ?? .max)
                && (ignoresRanges || missingFrom - writeOffset <= jumpDistance)
            if downloadWillReach {
                // A reader waits on this download now, so its failures reach the reader.
                isFilling = false
            } else {
                request(from: missingFrom)
            }
            let sequentialWait = ignoresRanges && downloadWillReach
            if sequentialWait { sequentialReadWaiters += 1 }
            condition.wait()
            if sequentialWait { sequentialReadWaiters -= 1 }
        }
    }

    // Call with `condition` locked. A gap asks for just its bytes; any other request runs to the end.
    private func request(from offset: Int64, to end: Int64? = nil, filling: Bool = false, reason: String = "request") {
        guard failure == nil, reconnectWork == nil else { return }
        lastRequestAt = clock.now()
        task?.cancel()
        watchdogWork?.cancel()
        fillWork?.cancel()
        fillWork = nil
        fillID += 1
        var request = URLRequest(url: url)
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue("bytes=\(offset)-" + (end.map { String($0 - 1) } ?? ""), forHTTPHeaderField: "Range")
        writeOffset = offset
        requestedOffset = offset
        requestEnd = end
        responseEnd = nil
        isFilling = filling
        bytesToDiscard = 0
        let now = clock.now()
        if startedAt == nil { startedAt = now }
        lastActivityAt = now
        requestCount += 1
        request.setValue(String(requestCount), forHTTPHeaderField: "X-Songbird-Attempt")
        do {
            request = try reconnectRequest?(request) ?? request
            guard let url = request.url else { throw URLError(.badURL) }
            try validateURL(url)
        } catch {
            failDownload(.network("reset"), reason: "reset")
            return
        }
        let next = sessions.dataTask(with: request, for: self)
        task = next
        StreamDiagnostics.recordRequest(
            songID: songID, route: "static", offset: offset, attempt: requestCount, reason: reason)
        next.resume()
        scheduleWatchdog()
    }

    func networkDidChange() {
        schedulingQueue.async { [weak self] in
            guard let self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            guard self.failure == nil, self.task != nil, self.reconnectWork == nil,
                self.clock.now() - self.lastActivityAt >= 0.75
            else { return }
            self.record(event: "reconnect", reason: "network-change")
            self.request(from: self.writeOffset, to: self.requestEnd, filling: self.isFilling, reason: "network-change")
            self.condition.broadcast()
        }
    }

    /// Under this long from a request to its connection closing, with nothing received, the server closed it.
    static let quickRefusal: TimeInterval = 2

    /// Why a song that never started gave up: "server" when the server answered with an error status, "refused"
    /// when it kept closing the connection at once (it can't open the song; asking smaller won't help), "stall"
    /// when nothing came in time.
    private var startupFailureReason: String {
        serverErrors > 0 ? "server" : quickRefusals > 0 ? "refused" : "stall"
    }

    // Call with `condition` locked. No reader can start a request while this work is pending.
    private func reconnect(reason: String) {
        guard failure == nil, reconnectWork == nil else { return }
        failedOnServerStatus = answeredWithServerError
        answeredWithServerError = false
        if isFilling {
            retryFill(reason: reason)
            return
        }
        let offset = writeOffset
        let end = requestEnd
        if reason == "reset", receivedByteCount == 0, let lastRequestAt, clock.now() - lastRequestAt < Self.quickRefusal
        {
            quickRefusals += 1
        }
        task?.cancel()
        task = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        let remaining =
            (startedAt ?? clock.now()) + startupTimeout
            - clock.now()
        if receivedByteCount == 0, remaining <= 0 {
            recordStartupRetry(reason: reason, decision: "startup-timeout", remaining: remaining)
            fail(.network(startupFailureReason), reason: startupFailureReason)
            return
        }
        guard let delay = reconnectPolicy.nextDelay() else {
            if receivedByteCount == 0 {
                recordStartupRetry(reason: reason, decision: "exhausted", remaining: remaining)
            }
            let why = (receivedByteCount == 0 && serverErrors > 0) || failedOnServerStatus ? "server" : reason
            fail(.network(why), reason: why)
            return
        }
        if receivedByteCount == 0 {
            recordStartupRetry(reason: reason, decision: "retry", delay: delay, remaining: remaining)
        }
        bytesSinceReconnect = 0
        record(event: "failure", reason: reason)
        let id = UUID()
        reconnectID = id
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            guard self.failure == nil, self.reconnectID == id else { return }
            self.reconnectWork = nil
            self.reconnectID = nil
            let remaining =
                (self.startedAt ?? self.clock.now()) + self.startupTimeout
                - self.clock.now()
            if self.receivedByteCount == 0, remaining <= 0 {
                self.recordStartupRetry(reason: reason, decision: "startup-timeout", remaining: remaining)
                self.fail(.network(self.startupFailureReason), reason: self.startupFailureReason)
                return
            }
            self.record(event: "reconnect", reason: reason)
            self.request(from: offset, to: end)
            self.condition.broadcast()
        }
        reconnectWork = work
        clock.schedule(max(0, delay), schedulingQueue, work)
        scheduleWatchdog()
        condition.broadcast()
    }

    // Call with `condition` locked. Socket activity resets the deadline without suspending it.
    private func scheduleWatchdog() {
        watchdogWork?.cancel()
        let now = clock.now()
        let deadline = watchdogDeadline(now: now)
        let generation = requestCount
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            guard self.failure == nil, self.task != nil || self.reconnectWork != nil,
                self.requestCount == generation
            else { return }
            let now = self.clock.now()
            let deadline = self.watchdogDeadline(now: now)
            if now < deadline {
                self.scheduleWatchdog()
            } else if self.receivedByteCount == 0 {
                self.recordStartupRetry(reason: "stall", decision: "startup-timeout", remaining: 0)
                self.fail(.network(self.startupFailureReason), reason: self.startupFailureReason)
            } else {
                self.reconnect(reason: "stall")
            }
        }
        watchdogWork = work
        clock.schedule(max(0, deadline - now), schedulingQueue, work)
    }

    private var startupTimeout: TimeInterval {
        standIn?.startupTimeout(insteadOf: ordinaryStartupTimeout) ?? ordinaryStartupTimeout
    }

    private func watchdogDeadline(now: TimeInterval) -> TimeInterval {
        let startupDeadline = (startedAt ?? now) + startupTimeout
        if receivedByteCount == 0 { return startupDeadline }
        return max(lastActivityAt + max(0.001, reconnectPolicy.stallTimeout), startupDeadline)
    }

    private func recordStartupRetry(reason: String, decision: String, delay: TimeInterval = 0, remaining: TimeInterval)
    {
        StreamDiagnostics.recordStartupRetry(
            songID: songID, route: "static", reason: reason, decision: decision,
            attempt: requestCount, delay: delay, remaining: remaining
        )
    }

    // Call with `condition` locked.
    private func fail(_ failure: Failure, reason: String) {
        self.failure = failure
        task?.cancel()
        task = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectID = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        fillWork?.cancel()
        fillWork = nil
        record(event: "failure", reason: reason)
        // A decoder that took the bytes over hears of the failure in turn with them.
        if forward != nil { callbackQueue.addOperation { [weak self] in self?.pumpForward() } }
        condition.broadcast()
    }

    // Call with `condition` locked once the running response has brought every byte it covers, or
    // has run into bytes already here: it's over even if the server leaves its connection open.
    private func finishResponse() {
        task?.cancel()
        task = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        moveOn()
    }

    // Where the running request stops: the end it asked for, or the end its response declared. A
    // server that ignores ranges sends the whole file whatever was asked.
    private var runningEnd: Int64? {
        ignoresRanges ? responseEnd : [requestEnd, responseEnd].compactMap { $0 }.min()
    }

    // Call on the session's delegate queue with `condition` unlocked. Hands the next run of bytes,
    // then the end, to the decoder that took the download over.
    private func pumpForward() {
        condition.lock()
        guard var next = forward, !next.finished else {
            condition.unlock()
            return
        }
        var bytes: Data?
        let count = available.contiguousCount(from: next.offset)
        if count > 0 {
            do {
                try handle.seek(toOffset: UInt64(next.offset))
                bytes = try handle.read(upToCount: Int(count))
                next.offset += Int64(bytes?.count ?? 0)
            } catch {
                fail(.network("decode"), reason: "decode")
            }
        }
        var end: (any Error)??
        if let contentLength, next.offset >= contentLength {
            end = .some(nil)
        } else if let failure {
            end = .some(failure)
        }
        next.finished = end != nil
        forward = next
        condition.unlock()
        if let bytes, !bytes.isEmpty { next.receive(bytes) }
        if let end { next.finish(end) }
    }

    // Call with `condition` locked. A gap that can't be fetched never fails what's already here.
    private func failDownload(_ failure: Failure, reason: String) {
        if isFilling { stopFilling(reason: reason) } else { fail(failure, reason: reason) }
    }

    // Call with `condition` locked after a response has brought everything it should. The next gap
    // downloads: the first one after this response, then the earliest, so a song started part way
    // through ends up whole on the phone.
    private func moveOn() {
        // A server that answers a gap with other bytes would otherwise be asked for it forever.
        if isFilling, available.contiguousCount(from: requestedOffset) == 0 {
            stopFilling(reason: "range")
            return
        }
        fillFailures = 0
        fillNextGap()
    }

    // Call with `condition` locked.
    private func fillNextGap() {
        guard failure == nil, task == nil, reconnectWork == nil, !stoppedFilling, let contentLength,
            let gap = available.firstGap(after: writeOffset, length: contentLength)
        else { return }
        request(from: gap.lowerBound, to: gap.upperBound, filling: true)
    }

    // Call with `condition` locked. Readers don't wait on a gap's retries, and they never fail the
    // stream: the gap is tried again after a pause for as long as the song is open.
    private func retryFill(reason: String) {
        task?.cancel()
        task = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        record(event: "failure", reason: reason)
        let delays = reconnectPolicy.delays
        let delay = delays.isEmpty ? 1 : delays[min(fillFailures, delays.count - 1)]
        fillFailures += 1
        fillID += 1
        let id = fillID
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            guard self.fillID == id else { return }
            self.fillWork = nil
            self.fillNextGap()
        }
        fillWork = work
        clock.schedule(max(0, delay), schedulingQueue, work)
    }

    // Call with `condition` locked. What's here keeps playing, and the song counts as loaded.
    private func stopFilling(reason: String) {
        task?.cancel()
        task = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        fillWork?.cancel()
        fillWork = nil
        isFilling = false
        stoppedFilling = true
        record(event: "failure", reason: reason)
        if let completion, !reportedEnd {
            reportedEnd = true
            schedulingQueue.async { completion(nil) }
        }
        condition.broadcast()
    }

    // Call with `condition` locked. True once, when every byte is in.
    private func takeCompletion() -> Bool {
        guard completion != nil, !reportedFile, let contentLength, contentLength > 0,
            available.contiguousCount(from: 0) >= contentLength
        else { return false }
        reportedFile = true
        reportedEnd = true
        return true
    }

    // Call with `condition` locked; diagnostics include identifiers and reason codes only.
    private func record(event: String, reason: String) {
        StreamDiagnostics.record(
            songID: songID, route: "static", event: event, bytes: receivedByteCount,
            elapsed: clock.now() - (startedAt ?? clock.now()),
            reason: reason, attempt: requestCount
        )
    }
}

// The server's certificate is answered for every stream at once, by `StreamSessions`.
extension StreamCache: StreamSessionClient {
    /// Records finished requests even after a seek has replaced the current task.
    func taskCollected(_ task: URLSessionTask, metrics: URLSessionTaskMetrics) {
        #if DEBUG
        FullNetworkLog.record(metrics, source: .stream)
        #endif
    }

    /// Rejects a redirect before sending audio requests to an unapproved host. One that leaves the server's host,
    /// as to a service's own file, goes on without the account's headers: they were meant for the server alone.
    func taskRedirected(
        _ redirected: URLSessionTask, response: HTTPURLResponse, newRequest request: URLRequest,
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
            completionHandler(
                RedirectHeaders.request(
                    request, from: redirected.originalRequest?.url ?? self.url, withholding: headers.keys
                ))
        } catch {
            failDownload(.network("reset"), reason: "reset")
            completionHandler(nil)
        }
    }

    func taskReceived(
        _ dataTask: URLSessionDataTask, response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        condition.lock()
        defer { condition.unlock() }
        guard dataTask === task, failure == nil else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            reconnect(reason: "reset")
            completionHandler(.cancel)
            return
        }
        StreamDiagnostics.recordPlaybackRequest(http, standIn: standIn)
        message = nil
        do {
            guard let url = response.url else { throw URLError(.badURL) }
            try validateURL(url)
        } catch {
            failDownload(.network("reset"), reason: "reset")
            completionHandler(.cancel)
            return
        }
        if StreamResponse.isWebPage(http) {
            record(event: "status", reason: "page")
            reconnect(reason: "reset")
            completionHandler(.cancel)
            return
        }
        if StreamResponse.isMessage(http) {
            message = Data()
            completionHandler(.allow)
            return
        }
        if let expected = headLength, (200...299).contains(http.statusCode) {
            // A file of another length, or from another service, isn't the one the head came from: its bytes would
            // decode as nonsense, so the song starts again without the head (`Failure.headMismatch`).
            let declared =
                http.statusCode == 206
                ? http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int64($0) }
                : (http.expectedContentLength > 0 ? http.expectedContentLength : nil)
            let provider = http.value(forHTTPHeaderField: Self.providerHeader)
            if declared.map({ $0 != expected }) == true || provider.map({ $0 != headProvider }) == true {
                failDownload(.network(Self.headMismatch), reason: Self.headMismatch)
                completionHandler(.cancel)
                return
            }
            if declared != nil { headLength = nil }
        } else if (200...299).contains(http.statusCode) {
            // A later range can come from another service too. Joined to what is here it would play as noise from
            // there on, and stay in the song cache.
            let declared =
                http.statusCode == 206
                ? http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int64($0) }
                : nil
            let provider = http.value(forHTTPHeaderField: Self.providerHeader)
            let isAnotherLength = declared.flatMap { total in contentLength.map { $0 != total } } == true
            let isAnotherService = provider.flatMap { name in answeredProvider.map { $0 != name } } == true
            if available.contiguousCount(from: 0) > 0 || receivedResponse, isAnotherLength || isAnotherService {
                record(event: "status", reason: "changed")
                failDownload(.headMismatch, reason: Self.headMismatch)
                completionHandler(.cancel)
                return
            }
        }
        if let provider = http.value(forHTTPHeaderField: Self.providerHeader), http.statusCode < 300 {
            answeredProvider = provider
        }
        // The same task may replay its original Range after a connection reset.
        let resumeOffset = writeOffset
        if resumeOffset > requestedOffset { record(event: "replay", reason: "reset") }
        switch http.statusCode {
        case 206:
            // Content-Range: bytes 1000-1999/123456
            let range = http.value(forHTTPHeaderField: "Content-Range")
            if let total = range?.split(separator: "/").last.flatMap({ Int64($0) }) {
                contentLength = total
            }
            let bounds = range?.split(separator: " ").last?.split(separator: "/").first?.split(separator: "-")
            if let start = bounds?.first.flatMap({ Int64($0) }) {
                bytesToDiscard = max(0, resumeOffset - start)
                writeOffset = max(resumeOffset, start)
            }
            responseEnd = bounds?.dropFirst().first.flatMap { Int64($0) }.map { $0 + 1 }
        case 200:
            // A full response proves ranges are ignored only when we requested a later byte.
            if requestedOffset > 0 { ignoresRanges = true }
            bytesToDiscard = resumeOffset
            if http.expectedContentLength > 0 { contentLength = http.expectedContentLength }
            responseEnd = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        default:
            // Written down on its own: the retry that follows is logged as a reset, like a dropped connection.
            record(event: "status", reason: "http-\(http.statusCode)")
            if StreamResponse.saysUnplayable(http) {
                failDownload(.unplayable, reason: "reset")
                completionHandler(.cancel)
                return
            }
            refused(status: http.statusCode)
            completionHandler(.cancel)
            return
        }
        if !receivedResponse {
            receivedResponse = true
            if http.expectedContentLength > 0 { responseLength = contentLength }
        }
        condition.broadcast()
        completionHandler(.allow)
    }

    // Call with `condition` locked.
    private func refused(status: Int) {
        guard status == 408 || status == 429 || (500...599).contains(status) else {
            failDownload(.httpStatus(status), reason: "reset")
            return
        }
        if status != 408 {
            serverErrors += 1
            answeredWithServerError = true
        }
        reconnect(reason: "reset")
    }

    func taskReceived(_ dataTask: URLSessionDataTask, data: Data) {
        // Runs after the unlock below, so the handlers never block readers.
        var completed = false
        defer {
            if completed { completion?(fileURL) }
            pumpForward()
        }
        condition.lock()
        defer { condition.unlock() }
        guard dataTask === task, failure == nil else { return }
        if message != nil {
            StreamResponse.append(data, to: &message)
            return
        }
        receivedByteCount += Int64(data.count)
        lastActivityAt = clock.now()
        scheduleWatchdog()
        let discarded = min(bytesToDiscard, Int64(data.count))
        bytesToDiscard -= discarded
        let remaining = data.dropFirst(Int(discarded))
        guard !remaining.isEmpty else {
            condition.broadcast()
            return
        }
        do {
            try handle.seek(toOffset: UInt64(writeOffset))
            try handle.write(contentsOf: remaining)
        } catch {
            let reason = Self.writeFailureReason(error)
            failDownload(.network(reason), reason: reason)
            return
        }
        available.insert(writeOffset..<(writeOffset + Int64(remaining.count)))
        writeOffset += Int64(remaining.count)
        if reconnectPolicy.attempts > 0 {
            // A reconnect that brings real audio back proves the connection works again, so a later drop gets
            // the full set of reconnects instead of failing the song.
            bytesSinceReconnect += Int64(remaining.count)
            if bytesSinceReconnect >= reconnectPolicy.refundBytes {
                reconnectPolicy.refund()
                bytesSinceReconnect = 0
            }
        }
        completed = takeCompletion()
        if let end = runningEnd ?? contentLength, writeOffset >= end {
            // Every byte this response covers is in: it's over, even if its connection stays open.
            finishResponse()
        } else if let contentLength, writeOffset < contentLength, available.contiguousCount(from: writeOffset) > 0 {
            // The rest of this response is already here, so the next gap downloads instead.
            finishResponse()
        }
        condition.broadcast()
    }

    func taskCompleted(_ finished: URLSessionTask, error: (any Error)?) {
        var completed = false
        defer {
            if completed { completion?(fileURL) }
            pumpForward()
        }
        condition.lock()
        defer { condition.unlock() }
        guard finished === task else { return }
        task = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        guard failure == nil else {
            condition.broadcast()
            return
        }
        if error != nil {
            reconnect(reason: "reset")
        } else if let message {
            let status = StreamResponse.status(ofMessage: message)
            record(event: "status", reason: "message-\(status)")
            self.message = nil
            refused(status: status)
        } else if receivedByteCount == 0 || bytesToDiscard > 0
            || (runningEnd ?? contentLength).map({ writeOffset < $0 }) == true
        {
            reconnect(reason: "EOF")
        } else {
            if contentLength == nil { contentLength = writeOffset }
            moveOn()
        }
        completed = takeCompletion()
        condition.broadcast()
    }
}

/// What a stream's answer says beyond its status.
enum StreamResponse {
    /// A 503 says the server is busy or between restarts, which waiting fixes, unless allstarr marks it as lasting:
    /// no source may play the song (each off, manual-only or without an account). Then the song is skipped at once,
    /// rather than held on "Waiting for server". Every other 503, a plain server's restart included, still waits.
    static func saysUnplayable(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "X-Allstarr-Playback")?.lowercased() == "unplayable"
    }

    /// Where in the song the answer begins, in seconds, from a server that says so.
    static func statedStart(_ response: HTTPURLResponse) -> TimeInterval? {
        response.value(forHTTPHeaderField: "X-Allstarr-Start-Seconds").flatMap(TimeInterval.init)
    }

    /// A web page where the song should be: the sign-in page of a hotel's Wi-Fi, or a proxy's own error page. The
    /// server hasn't been reached, so it counts as a lost connection.
    static func isWebPage(_ response: HTTPURLResponse) -> Bool {
        isSuccess(response) && ["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased())
    }

    /// Subsonic servers answer 200 to a song they won't send, with the reason in the body.
    static func isMessage(_ response: HTTPURLResponse) -> Bool {
        isSuccess(response)
            && ["application/json", "application/xml", "text/xml"].contains(response.mimeType?.lowercased())
    }

    /// Keeps the start of a message, where its reason is.
    static func append(_ data: Data, to message: inout Data?) {
        guard let count = message?.count, count < 16_384 else { return }
        message?.append(data.prefix(16_384 - count))
    }

    /// The HTTP status that says what a Subsonic error message does.
    static func status(ofMessage message: Data) -> Int {
        let text = String(bytes: message, encoding: .utf8) ?? ""
        // XML has code="40", JSON "code":40.
        switch text.firstMatch(of: /\bcode"?\s*[:=]\s*"?(\d+)/).flatMap({ Int($0.1) }) {
        case 40, 41, 42, 43, 44: return 401
        case 50, 60: return 403
        // Every other reason is about this song too, the general one (0) for a file missing on the server's disk
        // included: waiting for it would leave a quarter of a minute of silence before the next song.
        case .some: return 404
        case nil: return 500
        }
    }

    private static func isSuccess(_ response: HTTPURLResponse) -> Bool {
        (200...299).contains(response.statusCode)
    }
}
