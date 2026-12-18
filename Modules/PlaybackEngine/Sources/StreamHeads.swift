import Foundation
import SongbirdModels
import Synchronization

/// The first bytes of a song's file, fetched before the song is asked for, so a skip to it plays at once while the
/// rest is on its way (`StreamCache.withHead`).
public struct StreamHead: Sendable, Equatable {
    public let bytes: Data
    /// The whole file's length, as the server gave it.
    public let length: Int64
    /// The streaming service Allstarr took the bytes from (`X-Allstarr-Provider`), for a song it hadn't kept yet.
    public let provider: String?

    public init(bytes: Data, length: Int64, provider: String? = nil) {
        self.bytes = bytes
        self.length = length
        self.provider = provider
    }
}

/// Fetches the first seconds of upcoming songs.
/// Far from the server, a song that isn't on the phone took 1.65–2.1 s to sound after a skip: a new
/// connection, the request, then the start of the file arriving slowly over a connection just opened.
public enum StreamHeads {
    /// Fetches the first `count` bytes of the file at `url` on the session songs stream on, leaving the connection
    /// open for the next song's request. Throws unless the server answers with exactly that range, of a file longer
    /// than it; a redirect isn't followed.
    public static func fetch(
        url: URL, headers: [String: String], count: Int, validate: @escaping @Sendable (URL) throws -> Void
    ) async throws -> StreamHead {
        try await fetch(url: url, headers: headers, count: count, validate: validate, sessions: .live)
    }

    static func fetch(
        url: URL, headers: [String: String], count: Int, validate: @escaping @Sendable (URL) throws -> Void,
        sessions: StreamSessions
    ) async throws -> StreamHead {
        guard count > 0 else { throw URLError(.badURL) }
        try validate(url)
        var request = URLRequest(url: url)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=0-\(count - 1)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 15
        return try await HeadFetch(count: count, validate: validate).run(request, on: sessions)
    }
}

// `state` guards everything that changes; the callbacks run one at a time on `callbackQueue`.
private final class HeadFetch: StreamSessionClient, @unchecked Sendable {
    private struct State {
        var continuation: CheckedContinuation<StreamHead, any Error>?
        var task: URLSessionDataTask?
        var cancelled = false
        var bytes = Data()
        var expected: Int?
        var length: Int64?
        var provider: String?
    }

    let callbackQueue: OperationQueue
    private let count: Int
    private let validate: @Sendable (URL) throws -> Void
    private let state = Mutex(State())

    init(count: Int, validate: @escaping @Sendable (URL) throws -> Void) {
        self.count = count
        self.validate = validate
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "me.joshpatra.songbird.stream-head"
        callbackQueue = queue
    }

    func run(_ request: URLRequest, on sessions: StreamSessions) async throws -> StreamHead {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<StreamHead, any Error>) in
                let task = sessions.dataTask(with: request, for: self)
                let cancelled = state.withLock { state in
                    state.continuation = continuation
                    state.task = task
                    return state.cancelled
                }
                // A cancelled request still ends through the session, which lets go of this fetch.
                task.resume()
                if cancelled { task.cancel() }
            }
        } onCancel: {
            let task = state.withLock { state in
                state.cancelled = true
                return state.task
            }
            task?.cancel()
        }
    }

    private func finish(_ result: Result<StreamHead, any Error>) {
        let continuation = state.withLock { state in
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(with: result)
    }

    func taskReceived(
        _ task: URLSessionDataTask, response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        // Content-Range: bytes 0-1048575/31457280
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
            let url = response.url, (try? validate(url)) != nil,
            let range = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: " ").last,
            let length = range.split(separator: "/").last.flatMap({ Int64($0) }),
            let bounds = range.split(separator: "/").first?.split(separator: "-"), bounds.count == 2,
            bounds[0] == "0", let last = Int(bounds[1]), last + 1 <= count, Int64(last + 1) < length
        else {
            completionHandler(.cancel)
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        let provider = http.value(forHTTPHeaderField: StreamCache.providerHeader)
        state.withLock { state in
            state.expected = last + 1
            state.length = length
            state.provider = provider
        }
        completionHandler(.allow)
    }

    func taskReceived(_ task: URLSessionDataTask, data: Data) {
        state.withLock { state in
            guard let expected = state.expected else { return }
            state.bytes.append(data.prefix(max(0, expected - state.bytes.count)))
        }
    }

    func taskCompleted(_ task: URLSessionTask, error: (any Error)?) {
        let head = state.withLock { state -> StreamHead? in
            guard let expected = state.expected, let length = state.length, state.bytes.count == expected else {
                return nil
            }
            return StreamHead(bytes: state.bytes, length: length, provider: state.provider)
        }
        if let error {
            finish(.failure(error))
        } else if let head {
            finish(.success(head))
        } else {
            finish(.failure(URLError(.networkConnectionLost)))
        }
    }

    /// A head takes no redirect: it is the server's own file or nothing.
    func taskRedirected(
        _ task: URLSessionTask, response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func taskCollected(_ task: URLSessionTask, metrics: URLSessionTaskMetrics) {
        #if DEBUG
        FullNetworkLog.record(metrics, source: .head)
        #endif
    }
}
