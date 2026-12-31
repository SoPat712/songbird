import Foundation
import SongbirdModels

/// Asks LRCLIB for one song at a time, with a pause between requests, and leaves it alone when it says so or doesn't answer.
actor LrclibClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// LRCLIB wasn't asked, or gave no answer worth keeping. It can be asked again after this many seconds.
    struct Resting: Error, Equatable {
        let seconds: Double
    }

    /// Registered apps get higher limits (https://lrclib.net/developers). The id isn't secret; an unknown one is refused,
    /// so none is sent while this is empty.
    static let appID = ""
    static let maximumBytes = 2 * 1024 * 1024
    private static let address = "https://lrclib.net/api/get"
    /// LRCLIB asks for 200 to 500 ms between requests.
    private static let gap = 0.2...0.5
    /// How long it is left alone after the first, second, third… request in a row that brought no answer.
    private static let rests: [Double] = [15, 60, 300, 900]
    /// When it says that there were too many requests, but not how long to wait.
    private static let restWithoutHeader = 60.0

    private let transport: Transport
    private let appID: String
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Double) async throws -> Void
    private let random: @Sendable (ClosedRange<Double>) -> Double
    private var lastTurn: Task<Void, Never>?
    private var lastRequest: Date?
    private var restsUntil: Date?
    private var failures = 0

    init(
        transport: @escaping Transport = LrclibClient.send, appID: String = LrclibClient.appID,
        now: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        random: @escaping @Sendable (ClosedRange<Double>) -> Double = { .random(in: $0) }
    ) {
        self.transport = transport
        self.appID = appID
        self.now = now
        self.sleep = sleep
        self.random = random
    }

    /// Runs `work` once everything asked for before it is done, so there is never more than one request on its way. Work
    /// whose caller has gone by then never starts.
    func inTurn<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = lastTurn
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await work()
        }
        lastTurn = Task { _ = await task.result }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// The record for a song, or nil when LRCLIB has none: by its album first, then without it, since many songs are
    /// tagged with another release than the one LRCLIB knows.
    func record(for song: LrclibSong) async throws -> LrclibRecord? {
        if let album = song.album, let record = try await answer(to: request(for: song, album: album)) { return record }
        return try await answer(to: request(for: song, album: nil))
    }

    private func answer(to request: URLRequest) async throws -> LrclibRecord? {
        try await waitForTurn()
        let data: Data
        let response: HTTPURLResponse
        do {
            defer { lastRequest = now() }
            (data, response) = try await transport(request)
        } catch {
            // The song changed, or this device has no connection: neither says anything about LRCLIB.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            switch (error as? URLError)?.code {
            case .notConnectedToInternet, .cancelled: throw error
            // No lyrics are this long, whatever this record holds.
            case .dataLengthExceedsMaximum: return nil
            default: throw rest()
            }
        }
        let isJSON = response.mimeType == "application/json"
        switch response.statusCode {
        case 200 where isJSON:
            failures = 0
            // A record that can't be read is no better the next time.
            return try? JSONDecoder().decode(LrclibRecord.self, from: data)
        case 400 where isJSON, 404 where isJSON:
            failures = 0
            return nil
        case 429, 503:
            let asked = NetworkRetryPolicy.retryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: now())
            throw rest(for: asked ?? Self.restWithoutHeader)
        default:
            throw rest()
        }
    }

    private func waitForTurn() async throws {
        if let restsUntil {
            let left = restsUntil.timeIntervalSince(now())
            if left > 0 { throw Resting(seconds: left) }
        }
        guard let lastRequest else { return }
        let pause = random(Self.gap) - now().timeIntervalSince(lastRequest)
        // A clock that was set back must not hold it up.
        if pause > 0 { try await sleep(min(pause, Self.gap.upperBound)) }
    }

    /// Up to 30% longer than asked for, so that many phones turned away together don't come back together.
    private func rest(for seconds: Double? = nil) -> Resting {
        let seconds = seconds ?? Self.rests[min(failures, Self.rests.count - 1)]
        failures += 1
        let longer = max(1, seconds) * (1 + random(0...0.3))
        restsUntil = now().addingTimeInterval(longer)
        return Resting(seconds: longer)
    }

    private func request(for song: LrclibSong, album: String?) throws -> URLRequest {
        var fields = [("track_name", song.title), ("artist_name", song.artist)]
        if let album { fields.append(("album_name", album)) }
        if let length = song.length { fields.append(("duration", String(length))) }
        // Written out in full: URLComponents leaves "+" as it is, which a server reads as a space.
        let query = fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? "")" }
        guard let url = URL(string: Self.address + "?" + query.joined(separator: "&")) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // URLSession adds the device's languages otherwise.
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        if !appID.isEmpty { request.setValue(appID, forHTTPHeaderField: "Lrclib-App-Id") }
        return request
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "Songbird/\(version) (https://projects.joshpatra.me/songbird/)"
    }()

    // MARK: The network

    /// A session of its own: it keeps no cookies and no copies, and knows nothing of the servers' headers and certificates.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.timeoutIntervalForResource = 20
        return URLSession(
            configuration: configuration.gatedByOfflineMode(), delegate: NoRedirects(), delegateQueue: nil)
    }()

    static let send: Transport = { request in
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.expectedContentLength <= Int64(maximumBytes) else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maximumBytes { throw URLError(.dataLengthExceedsMaximum) }
        }
        return (data, response)
    }

    /// The song's name goes to LRCLIB and nowhere else.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }
}
