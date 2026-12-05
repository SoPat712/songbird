import SongbirdModels
import Foundation
import Synchronization

/// The URL session songs' streams make their requests on, and which stream each request's answer goes to.
///
/// The app's streams share one (`live`), so a song that isn't on the phone yet can start on a connection an earlier
/// request left open instead of opening one of its own: one round trip to the server less, which was about 260 ms
/// on a connection far from the server (2026-12-02). A stream
/// made with a configuration of its own, as in tests, gets a session of its own, as every stream had before.
///
/// Each request's callbacks reach its stream in order, on the stream's own queue, so one stream's work never holds
/// up another's answers. A stream is held from its request until that request ends, as a session holds its delegate.
final class StreamSessions: NSObject, @unchecked Sendable {
    /// The session the app's streams share.
    static let live = StreamSessions(configuration: .default, isShared: true)

    /// Whether the app's streams share `live` (`-SongbirdDebugOwnSessions` turns it off in test builds).
    static let sharesConnections: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugOwnSessions")
        #else
        true
        #endif
    }()

    let isShared: Bool
    private(set) var session: URLSession!
    // Guarded by its own lock: the stream each running request belongs to.
    private let clients = Mutex<[Int: any StreamSessionClient]>([:])

    init(configuration: URLSessionConfiguration, isShared: Bool = false) {
        self.isShared = isShared
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "me.joshpatra.songbird.stream-sessions"
        session = URLSession(configuration: configuration.gatedByOfflineMode(), delegate: self, delegateQueue: queue)
    }

    /// A request for `client`, not yet resumed.
    func dataTask(with request: URLRequest, for client: any StreamSessionClient) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        clients.withLock { $0[task.taskIdentifier] = client }
        return task
    }

    /// The stream is done with its session: a session of its own ends with everything on it; the shared one stays.
    func finish() {
        guard !isShared else { return }
        session.invalidateAndCancel()
    }

    /// Requests still running on this session, for tests.
    var runningRequests: Int { clients.withLock { $0.count } }

    private func client(for task: URLSessionTask, ending: Bool = false) -> (any StreamSessionClient)? {
        clients.withLock { ending ? $0.removeValue(forKey: task.taskIdentifier) : $0[task.taskIdentifier] }
    }
}

/// A stream whose requests run on a `StreamSessions` session. Its callbacks run on `callbackQueue`, one at a time.
protocol StreamSessionClient: AnyObject, Sendable {
    var callbackQueue: OperationQueue { get }
    func taskReceived(
        _ task: URLSessionDataTask, response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    )
    func taskReceived(_ task: URLSessionDataTask, data: Data)
    func taskCompleted(_ task: URLSessionTask, error: (any Error)?)
    func taskRedirected(
        _ task: URLSessionTask, response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    )
    func taskCollected(_ task: URLSessionTask, metrics: URLSessionTaskMetrics)
}

extension StreamSessions: URLSessionDataDelegate {
    /// Lets through a server whose certificate the listener chose to trust, and leaves every other to iOS
    /// (`ServerTrust`).
    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let client = client(for: task) else {
            completionHandler(nil)
            return
        }
        client.callbackQueue.addOperation {
            client.taskRedirected(task, response: response, newRequest: request, completionHandler: completionHandler)
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let client = client(for: dataTask) else {
            completionHandler(.cancel)
            return
        }
        client.callbackQueue.addOperation {
            client.taskReceived(dataTask, response: response, completionHandler: completionHandler)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let client = client(for: dataTask) else { return }
        client.callbackQueue.addOperation { client.taskReceived(dataTask, data: data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let client = client(for: task) else { return }
        client.callbackQueue.addOperation { client.taskCollected(task, metrics: metrics) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let client = client(for: task, ending: true) else { return }
        client.callbackQueue.addOperation { client.taskCompleted(task, error: error) }
    }
}
