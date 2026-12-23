import Foundation
import Synchronization
import WatchConnectivity
import WatchLink

/// The iPhone as the Watch's music source, over WatchConnectivity. States arrive as the application context
/// (and as messages while the app is open); everything else is a request with a reply. Decoding happens on
/// WatchConnectivity's own queue, off the main actor.
final class PhoneLink: NSObject, WCSessionDelegate, WatchMusicSource, @unchecked Sendable {
    let events: AsyncStream<WatchSourceEvent>
    private let continuation: AsyncStream<WatchSourceEvent>.Continuation
    /// A reply that hasn't come by now isn't coming; the screens say so instead of waiting. A play or a page waits for
    /// the music server behind the iPhone, which can take twenty seconds: the Watch said that the iPhone didn't
    /// respond, and then the music started.
    private static func timeout(for request: WatchRequest) -> Duration {
        switch request {
        case .command(.play), .browse: .seconds(30)
        default: .seconds(12)
        }
    }

    override init() {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
        super.init()
    }

    func start() {
        let session = WCSession.default
        guard session.delegate == nil else { return }
        session.delegate = self
        session.activate()
    }

    func send(_ request: WatchRequest) async throws -> WatchReply {
        let session = WCSession.default
        // Right after launch the session is still activating; a request then waits for it briefly.
        for _ in 0..<20 where session.activationState != .activated {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard session.activationState == .activated, session.isReachable else { throw WatchFailure.unavailable }
        let data = try WatchWire.encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            let reply = ReplyOnce(continuation)
            session.sendMessageData(
                data,
                replyHandler: { data in
                    do {
                        reply.finish(.success(try WatchWire.decode(WatchReply.self, from: data)))
                    } catch {
                        reply.finish(.failure(WatchFailure.invalid))
                    }
                },
                errorHandler: { _ in
                    reply.finish(.failure(WatchFailure.unavailable))
                })
            reply.expire(after: Self.timeout(for: request))
        }
    }

    func waitForDelivery() async {
        let session = WCSession.default
        for _ in 0..<50 where session.activationState != .activated || session.hasContentPending {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    // MARK: WCSessionDelegate

    func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?
    ) {
        if let data = session.receivedApplicationContext[WatchLink.stateKey] as? Data { publish(data) }
        continuation.yield(.reachable(activationState == .activated && session.isReachable))
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        continuation.yield(.reachable(session.isReachable))
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if let data = applicationContext[WatchLink.stateKey] as? Data { publish(data) }
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        publish(messageData)
    }

    private func publish(_ data: Data) {
        guard let state = try? WatchWire.decode(WatchPhoneState.self, from: data) else { return }
        continuation.yield(.state(state))
    }
}

/// Resumes a request's continuation once: with the reply, the send's error, or the timeout, whichever is first.
private final class ReplyOnce: Sendable {
    private struct Waiting {
        var continuation: CheckedContinuation<WatchReply, any Error>?
        var timeout: Task<Void, Never>?
    }

    private let waiting: Mutex<Waiting>

    init(_ continuation: CheckedContinuation<WatchReply, any Error>) {
        waiting = Mutex(Waiting(continuation: continuation))
    }

    func expire(after duration: Duration) {
        // Holds this until it fires or a reply cancels it, so the request always finishes.
        let timeout = Task {
            do { try await Task.sleep(for: duration) } catch { return }
            self.finish(.failure(WatchFailure.unavailable))
        }
        let finished = waiting.withLock { waiting in
            waiting.timeout = timeout
            return waiting.continuation == nil
        }
        if finished { timeout.cancel() }
    }

    func finish(_ result: Result<WatchReply, any Error>) {
        let (continuation, timeout) = waiting.withLock { waiting in
            defer { waiting = Waiting() }
            return (waiting.continuation, waiting.timeout)
        }
        timeout?.cancel()
        continuation?.resume(with: result)
    }
}
