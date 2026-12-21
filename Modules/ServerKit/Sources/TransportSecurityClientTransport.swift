import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession
import SongbirdModels

/// Checks generated requests at the transport boundary, including URLSession redirects, and tries reads again
/// after a dropped connection or a busy server (`NetworkRetryPolicy`).
struct TransportSecurityClientTransport: ClientTransport {
    let policy: TransportSecurityPolicy
    let transport: any ClientTransport
    /// How reads are tried again. The app's own URLSession transport retries them; a transport a test supplies
    /// sees each request once unless the test asks for retries.
    let retries: NetworkRetryPolicy

    init(policy: TransportSecurityPolicy, transport: any ClientTransport, retries: NetworkRetryPolicy? = nil) {
        self.policy = policy
        self.transport = transport
        self.retries = retries ?? (transport is URLSessionTransport ? .standard : .never)
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        try policy.validate(baseURL)
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
            let path = URLComponents(string: request.path ?? "")
        else { throw URLError(.badURL) }
        components.percentEncodedPath += path.percentEncodedPath
        components.percentEncodedQuery = path.percentEncodedQuery
        guard let url = components.url else { throw URLError(.badURL) }
        try policy.validate(url)
        // Only reads without a body are sent twice: a body may stream once, and a change mustn't happen twice.
        let retries = body == nil && NetworkRetryPolicy.isIdempotent(request.method.rawValue) ? self.retries : .never

        // The generated transport's streaming implementation installs its own task delegate.
        // Send through the policy instead so that delegate cannot bypass redirect validation.
        guard let sessionTransport = transport as? URLSessionTransport else {
            let transport = transport
            let reply = try await retries.run { _ -> NetworkAttemptResult<TransportReply> in
                let (response, responseBody) = try await transport.send(
                    request, body: body, baseURL: baseURL, operationID: operationID
                )
                return Self.outcome(TransportReply(response: response, body: responseBody))
            }
            return (reply.response, reply.body)
        }
        var outgoing = URLRequest(url: url)
        outgoing.httpMethod = request.method.rawValue
        if let limit = Self.timeLimit(method: request.method.rawValue, url: url) { outgoing.timeoutInterval = limit }
        for field in request.headerFields {
            outgoing.addValue(field.value, forHTTPHeaderField: field.name.rawName)
        }
        if let body { outgoing.httpBody = try await Data(collecting: body, upTo: .max) }
        let session = sessionTransport.configuration.session
        if retries.maxAttempts > 1 {
            // A read arrives whole before it's passed on, so a connection lost partway through the answer is tried
            // again like one lost before it. The generated client reads every answer whole anyway to decode it.
            let policy = policy
            let prepared = outgoing
            let reply = try await retries.run { _ -> NetworkAttemptResult<TransportReply> in
                let (data, response) = try await policy.data(for: prepared, session: session)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                return Self.outcome(TransportReply(response: Self.response(http), body: HTTPBody(data)))
            }
            return (reply.response, reply.body)
        }
        let (bytes, response) = try await policy.bytes(for: outgoing, session: session)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        let length: HTTPBody.Length =
            response.expectedContentLength >= 0 ? .known(response.expectedContentLength) : .unknown
        return (
            Self.response(http),
            HTTPBody(TransportResponseBytes(bytes: bytes), length: length, iterationBehavior: .single)
        )
    }

    /// How long a request may go without hearing from the server, or nil for the system's minute. A page whose
    /// connection died silently used to shimmer for that whole minute. A read that ran this long isn't tried again
    /// (`NetworkRetryPolicy.window`). What the server itself has to work out or fetch from a streaming service
    /// (`ext-` ids, searches, mixes, similar music) can rightly take longer and keeps the minute.
    static func timeLimit(method: String, url: URL) -> TimeInterval? {
        let path = url.path(percentEncoded: false)
        let query = url.query(percentEncoded: false) ?? ""
        let isSlowWork =
            path.contains("/ext-") || query.contains("ext-") || path.hasSuffix("/InstantMix")
            || path.hasSuffix("/Similar") || query.localizedCaseInsensitiveContains("searchTerm=")
        let isRead = NetworkRetryPolicy.isIdempotent(method)
        // A change made through allstarr may wait for a service as well.
        if isSlowWork || (!isRead && path.contains("/allstarr/")) { return nil }
        return isRead ? 20 : 30
    }

    /// One try's answer, kept whole so a busy one can still be passed on when no tries are left.
    struct TransportReply: Sendable {
        let response: HTTPResponse
        let body: HTTPBody?
    }

    /// A 429 or 502–504 asks for another try, after the server's Retry-After when it sent one.
    static func outcome(_ reply: TransportReply) -> NetworkAttemptResult<TransportReply> {
        guard NetworkRetryPolicy.isTransient(status: reply.response.status.code) else { return .answer(reply) }
        return .busy(reply, retryAfter: NetworkRetryPolicy.retryAfter(reply.response.headerFields[.retryAfter]))
    }

    private static func response(_ http: HTTPURLResponse) -> HTTPResponse {
        var result = HTTPResponse(status: .init(code: http.statusCode))
        for (key, value) in http.allHeaderFields {
            guard let key = key as? String, let name = HTTPField.Name(key), let value = value as? String else {
                continue
            }
            result.headerFields.append(HTTPField(name: name, value: value))
        }
        return result
    }
}

private struct TransportResponseBytes: AsyncSequence, Sendable {
    typealias Element = ArraySlice<UInt8>

    final class Lifetime: Sendable {
        let task: URLSessionTask
        init(_ task: URLSessionTask) { self.task = task }
        deinit { task.cancel() }
    }

    let bytes: URLSession.AsyncBytes
    private let lifetime: Lifetime

    init(bytes: URLSession.AsyncBytes) {
        self.bytes = bytes
        lifetime = Lifetime(bytes.task)
    }

    func makeAsyncIterator() -> Iterator {
        Iterator(bytes: bytes.makeAsyncIterator(), lifetime: lifetime)
    }

    struct Iterator: AsyncIteratorProtocol {
        var bytes: URLSession.AsyncBytes.Iterator
        let lifetime: Lifetime

        mutating func next() async throws -> ArraySlice<UInt8>? {
            do {
                var chunk: [UInt8] = []
                chunk.reserveCapacity(16_384)
                while chunk.count < 16_384, let byte = try await bytes.next() { chunk.append(byte) }
                return chunk.isEmpty ? nil : chunk[...]
            } catch {
                lifetime.task.cancel()
                throw error
            }
        }
    }
}

extension URLSession {
    /// Server API traffic. URLSession.shared allows only a few connections per host, so a screen's parallel
    /// requests waited in the app for a free connection: about 300 ms with ten in flight.
    ///
    /// iOS asks a session's delegate, not a request's, whether to trust a server, so the session has one for
    /// that alone: it lets through a server whose certificate the listener chose to trust (`ServerTrust`).
    public static let api: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 12
        return URLSession(
            configuration: configuration.gatedByOfflineMode(),
            delegate: ServerTrustDelegate.shared, delegateQueue: nil
        )
    }()
}

extension URLSessionTransport {
    /// The generated clients' transport, on the API session.
    public static var api: URLSessionTransport { URLSessionTransport(configuration: .init(session: .api)) }
}
