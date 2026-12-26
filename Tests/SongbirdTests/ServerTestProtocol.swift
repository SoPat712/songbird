import Foundation
import Synchronization
import Testing

/// An isolated URLSession whose requests are answered in memory, without a network connection.
final class ServerTestSession: Sendable {
    let address: URL
    let session: URLSession

    convenience init(reply: @escaping @Sendable (URLRequest) async throws -> (HTTPURLResponse, Data)) {
        self.init(chunks: { request in
            let (response, data) = try await reply(request)
            return (
                response,
                AsyncThrowingStream { continuation in
                    continuation.yield(data)
                    continuation.finish()
                }
            )
        })
    }

    static func streaming(
        reply: @escaping @Sendable (URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>)
    ) -> ServerTestSession {
        ServerTestSession(chunks: reply)
    }

    private init(
        chunks: @escaping @Sendable (URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>)
    ) {
        address = URL(string: "https://\(UUID().uuidString.lowercased()).test")!
        ServerTestProtocol.register(chunks, for: address.host()!)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ServerTestProtocol.self]
        session = URLSession(configuration: configuration)
    }

    deinit {
        ServerTestProtocol.unregister(address.host()!)
        session.endRequests()
    }
}

extension URLSession {
    /// Ends a test's requests and leaves the session itself. A check that outlives its test, such as the one for an
    /// expired sign-in, may still ask on it, and a request on an invalidated session ends the whole test run; this
    /// way it gets an error.
    func endRequests() {
        getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }
}

struct ServerTestSessionTests {
    @Test func aRequestAfterTheServerIsGoneFailsLikeAnyOther() async throws {
        var server: ServerTestSession? = ServerTestSession { _ in throw URLError(.badServerResponse) }
        let session = try #require(server?.session)
        let address = try #require(server?.address)
        server = nil
        await #expect(throws: URLError.self) { _ = try await session.data(from: address) }
    }
}

// URLSession owns request/client. The `replies` Mutex guards the registry; the `loading`
// Mutex guards each request's task and cancellation state.
private final class ServerTestProtocol: URLProtocol, @unchecked Sendable {
    typealias Reply = @Sendable (URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>)

    private struct Loading {
        var task: Task<Void, Never>?
        var stopped = false
    }

    private static let replies = Mutex<[String: Reply]>([:])
    private let loading = Mutex(Loading())

    static func register(_ reply: @escaping Reply, for host: String) {
        replies.withLock { $0[host] = reply }
    }

    static func unregister(_ host: String) {
        _ = replies.withLock { $0.removeValue(forKey: host) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host(),
            let reply = Self.replies.withLock({ $0[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let request = self.request
        let task = Task { @Sendable [self] in
            do {
                let (response, chunks) = try await reply(request)
                try Task.checkCancellation()
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                for try await data in chunks {
                    try Task.checkCancellation()
                    client?.urlProtocol(self, didLoad: data)
                }
                try Task.checkCancellation()
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                guard !Task.isCancelled else { return }
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
        loading.withLock {
            if $0.stopped {
                task.cancel()
            } else {
                $0.task = task
            }
        }
    }

    override func stopLoading() {
        let task = loading.withLock {
            $0.stopped = true
            let task = $0.task
            $0.task = nil
            return task
        }
        task?.cancel()
    }
}
