import SongbirdModels
import Foundation
import Observation
import Synchronization

/// Owns an account's foreground event connection. The app calls start/stop for scene and account changes.
@MainActor
@Observable
public final class AllstarrEvents {
    /// Whether streaming or reconnecting is active.
    public private(set) var isRunning = false
    /// Whether an event-stream response is currently open.
    public private(set) var isConnected = false
    /// Increases with every resync delivered: a ready frame after a gap long enough to have missed events, or
    /// a subscriber that fell behind.
    public private(set) var resyncCount = 0
    /// The latest decoded server error, cleared when a connection succeeds.
    public private(set) var lastError: AllstarrServiceError?
    /// How long the stream can go unheard before a ready frame means events may have been missed. allstarr
    /// pings every 25 seconds, so a connection that drops and comes straight back, or the first connection for
    /// an account, doesn't reload everything (allstarr, 2026-11-08).
    @ObservationIgnored var missedEventsThreshold: Duration = .seconds(30)

    @ObservationIgnored private let service: AllstarrService
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let heard = AllstarrEventsHeard()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runId: UUID?
    @ObservationIgnored private var subscribers: [UUID: AsyncStream<AllstarrEvent>.Continuation] = [:]

    private final class Owner {
        weak var events: AllstarrEvents?
        init(_ events: AllstarrEvents) { self.events = events }
    }

    private static var owners: [String: Owner] = [:]

    /// Shares the service's connection snapshot, authentication, capabilities, and details cache.
    public init(service: AllstarrService, session: URLSession = .api) {
        self.service = service
        self.session = session
    }

    deinit {
        task?.cancel()
        for subscriber in subscribers.values { subscriber.finish() }
    }

    /// Creates an independent subscriber stream. Each subscriber receives every subsequent hint.
    /// Streams survive stop/start; a reconnect that may have missed events sends resync to reload state.
    public func events() -> AsyncStream<AllstarrEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<AllstarrEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor [weak self] in self?.subscribers[id] = nil }
        }
        return stream
    }

    /// Starts once when events are supported, replacing any older owner of this account's stream.
    public func start() {
        guard !isRunning, service.supports(.events) || service.supports(.v2Events) else { return }
        Self.owners = Self.owners.filter { $0.value.events != nil }
        Self.owners[accountKey]?.events?.stop()
        Self.owners[accountKey] = Owner(self)
        let id = UUID()
        runId = id
        isRunning = true
        lastError = nil
        task = Task { [weak self, service, session, heard, missedEventsThreshold] in
            await AllstarrEventReader.run(
                service: service, session: session, heard: heard, threshold: missedEventsThreshold
            ) { [weak self] update in
                await self?.receive(update, runId: id)
            }
        }
    }

    /// Cancels the active request and pending reconnect delay when leaving the foreground or account.
    public func stop() {
        runId = nil
        task?.cancel()
        task = nil
        isRunning = false
        isConnected = false
        if Self.owners[accountKey]?.events === self { Self.owners[accountKey] = nil }
    }

    /// Treats anything sent after `instant` as possibly unread, as when Songbird was suspended with the stream
    /// open, so the next ready frame reloads.
    public func assumeMissedEvents(since instant: ContinuousClock.Instant) {
        heard.limit(to: instant)
    }

    private var accountKey: String {
        let connection = service.connection
        return connection.baseURL.absoluteString + "\n" + connection.userId
    }

    private func receive(_ update: AllstarrEventReader.Update, runId: UUID) {
        guard self.runId == runId else { return }
        switch update {
        case .connected:
            isConnected = true
            lastError = nil
        case let .disconnected(error):
            isConnected = false
            lastError = error
        case .stopped:
            stop()
        case let .ready(missedEvents):
            if missedEvents { publish(.resync) }
        case let .event(event):
            publish(event)
        }
    }

    func publish(_ event: AllstarrEvent) {
        if event == .resync { resyncCount += 1 }
        for subscriber in subscribers.values {
            if case .dropped = subscriber.yield(event), event != .resync {
                // A resync also covers any hint displaced while adding the resync itself.
                subscriber.yield(.resync)
            }
        }
    }
}

/// When the stream last proved it was delivering, written by the reader as bytes arrive, and where a v2 stream
/// had got to, so a later connection resumes from there.
private final class AllstarrEventsHeard: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    private let eventID = Mutex<String?>(nil)

    /// The last v2 frame id read, kept across the stream's stops and starts.
    var cursor: String? {
        get { eventID.withLock { $0 } }
        set { eventID.withLock { $0 = newValue } }
    }

    /// How long it has been since then, marking now as heard.
    func gap(now: ContinuousClock.Instant = .now) -> Duration {
        instant.withLock { last in
            defer { last = now }
            return last.duration(to: now)
        }
    }

    func mark(_ now: ContinuousClock.Instant = .now) {
        instant.withLock { $0 = now }
    }

    func limit(to instant: ContinuousClock.Instant) {
        self.instant.withLock { $0 = min($0, instant) }
    }
}

private enum AllstarrEventReader {
    enum Update: Sendable {
        case connected
        case disconnected(AllstarrServiceError?)
        /// A connection's ready frame; `missedEvents` when the stream went unheard long enough to miss some.
        case ready(missedEvents: Bool)
        case event(AllstarrEvent)
        case stopped
    }

    // Network iteration and framing run away from the main actor, including during large bursts.
    static func run(
        service: AllstarrService, session: URLSession, heard: AllstarrEventsHeard, threshold: Duration,
        receive: @Sendable (Update) async -> Void
    ) async {
        let connection = service.connection
        // v2's stream has a cursor: a connection that resumes from one is sent what it missed, or told to read
        // state again when that is too far back. v1's can only say "ready", and time decides what was missed.
        var usesCursor = usesV2(service)
        var backoff = 1.0
        while !Task.isCancelled {
            let started = ContinuousClock.now
            guard let url = try? connection.url(path: ["allstarr", usesCursor ? "v2" : "v1", "events"], query: []) else {
                await receive(.stopped)
                return
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            var cursor = usesCursor ? heard.cursor : nil
            let resumes = cursor != nil
            if let cursor { request.setValue(cursor, forHTTPHeaderField: "Last-Event-ID") }
            do {
                let (bytes, response) = try await connection.securityPolicy.bytes(for: request, session: session)
                defer { bytes.task.cancel() }
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                guard http.statusCode == 200 else {
                    var data = Data()
                    for try await byte in bytes {
                        data.append(byte)
                        if data.count >= 64 * 1024 { break }
                    }
                    throw AllstarrServiceError.response(status: http.statusCode, data: data)
                }
                guard http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/event-stream") == true else {
                    throw URLError(.badServerResponse)
                }
                await receive(.connected)
                trace("connected to \(usesCursor ? "v2" : "v1")\(cursor.map { ", resuming from \($0)" } ?? "")")
                var parser = AllstarrEventParser()
                var isReady = false
                for try await byte in bytes {
                    try Task.checkCancellation()
                    // Every line after the ready frame, pings included, shows the stream is still delivering.
                    if isReady, byte == 0x0A || byte == 0x0D { heard.mark() }
                    for frame in parser.frames(byte) {
                        switch frame {
                        case .ready:
                            // The details cache is the facts store's to drop: it knows what is still on its way.
                            // A connection that resumed has just been sent what it missed; any other can only
                            // go by how long the stream went unheard.
                            let gap = heard.gap()
                            isReady = true
                            try Task.checkCancellation()
                            trace("ready (id \(parser.lastEventID ?? "none"))\(!resumes && gap >= threshold ? ", reloading" : "")")
                            await receive(.ready(missedEvents: resumes ? false : gap >= threshold))
                        case .resync:
                            try Task.checkCancellation()
                            trace("resync")
                            await receive(.ready(missedEvents: true))
                        case let .event(event):
                            trace("\(event)")
                            await invalidate(event, service: service)
                            try Task.checkCancellation()
                            await receive(.event(event))
                        }
                    }
                    // The cursor moves once a frame's events are handed on, so one cut short is sent again.
                    if usesCursor, byte == 0x0A || byte == 0x0D, parser.lastEventID != cursor {
                        cursor = parser.lastEventID
                        heard.cursor = cursor
                    }
                }
                trace("stream ended")
                await receive(.disconnected(nil))
            } catch {
                guard !Task.isCancelled else { break }
                trace("failed: \(error)")
                let error = error as? AllstarrServiceError
                // A server that advertises v2's stream and then refuses it (seen 2026-11-17: 401 to the app's own
                // authorization) still has v1's, while v1 exists: the app goes on hearing events through that.
                if usesCursor, service.supports(.events), Self.isRefusal(error) {
                    usesCursor = false
                    trace("falling back to v1")
                    continue
                }
                await receive(.disconnected(error))
                if error == .notFound {
                    await receive(.stopped)
                    return
                }
            }
            guard !Task.isCancelled else { break }
            if started.duration(to: .now) >= .seconds(60) { backoff = 1 }
            let delay = min(60, backoff * Double.random(in: 1...1.2))
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
            backoff = min(60, backoff * 2)
        }
    }

    private static func isRefusal(_ error: AllstarrServiceError?) -> Bool {
        switch error {
        case .notFound: true
        case let .server(statusCode, _, _): statusCode == 401 || statusCode == 403 || statusCode == 405
        default: false
        }
    }

    /// `-SongbirdDebugEventsTrace`: says on stderr what the stream does (connections, ready frames, events).
    private static func trace(_ message: @autoclosure () -> String) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugEventsTrace") else { return }
        FileHandle.standardError.write(Data("EVENTS \(message())\n".utf8))
        #endif
    }

    private static func usesV2(_ service: AllstarrService) -> Bool {
        #if DEBUG
        // `-SongbirdDebugEventsV1`: the older stream, to compare the two on one build.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugEventsV1") { return service.supports(.v2Events) && !service.supports(.events) }
        #endif
        return service.supports(.v2Events)
    }

    private static func invalidate(_ event: AllstarrEvent, service: AllstarrService) async {
        switch event {
        case let .keepUpdated(id, _, _), let .matchUpdated(id, _), let .lyricsUpdated(id, _), let .playbackUpdated(id),
             let .trackLoudnessUpdated(id, _):
            await service.invalidateDetails(for: [id])
        // A library add sends many progress events; the facts store drops an item's details itself once it's in.
        case .resync, .mixUpdated, .releasesUpdated, .libraryAdditionUpdated, .libraryRequestUpdated, .preferencesUpdated:
            break
        }
    }
}
