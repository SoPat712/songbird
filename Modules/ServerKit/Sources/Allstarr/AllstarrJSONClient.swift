import Foundation
import SongbirdModels

/// Calls allstarr client API routes the generated client doesn't describe yet, with the connection's
/// authorization and transport security. Errors map the way the generated client's do.
public struct AllstarrJSONClient: Sendable {
    public let connection: JellyfinConnection
    private let session: URLSession

    public init(connection: JellyfinConnection, session: URLSession = .api) {
        self.connection = connection
        self.session = session
    }

    /// Reads `path` (relative to the server, such as "allstarr/v1/me/stats") as JSON.
    public func get<Value: Decodable & Sendable>(
        _ path: String, query: [URLQueryItem] = [], as type: Value.Type = Value.self
    ) async throws -> Value {
        let request = try makeRequest("GET", path: path, query: query)
        return try decode(Value.self, from: try await send(request))
    }

    /// Sends `body` as JSON and reads the answer as JSON. An idempotency key lets a retried add count once.
    public func post<Body: Encodable & Sendable, Value: Decodable & Sendable>(
        _ path: String, body: Body, idempotencyKey: String? = nil, timeout: TimeInterval? = nil,
        as type: Value.Type = Value.self
    ) async throws -> Value {
        var request = try makeRequest("POST", path: path)
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let idempotencyKey { request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        request.httpBody = try JSONEncoder().encode(body)
        return try decode(Value.self, from: try await send(request))
    }

    /// Changes part of a resource and reads the result, such as one listener preference.
    public func patch<Body: Encodable & Sendable, Value: Decodable & Sendable>(
        _ path: String, body: Body, as type: Value.Type = Value.self
    ) async throws -> Value {
        var request = try makeRequest("PATCH", path: path)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try decode(Value.self, from: try await send(request))
    }

    /// Posts without a body and ignores what comes back, for actions such as cancel.
    public func post(_ path: String) async throws {
        _ = try await send(try makeRequest("POST", path: path))
    }

    private func makeRequest(_ method: String, path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        let base = connection.baseURL.appendingPathComponent("", isDirectory: true)
        guard var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else {
            throw AllstarrServiceError.invalidRequest("Bad allstarr path \(path)")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw AllstarrServiceError.invalidRequest("Bad allstarr path \(path)") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        // The listener's own headers first, for a server behind a protected address; the account's stay on top.
        connection.customHeaders.apply(to: &request)
        request.setValue(connection.authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        // Reads are tried again after a dropped connection or a busy server; a POST is sent once.
        let retries =
            NetworkRetryPolicy.isIdempotent(request.httpMethod ?? "GET") ? NetworkRetryPolicy.standard : .never
        let policy = connection.securityPolicy
        let session = session
        let (data, response) = try await retries.run { _ -> NetworkAttemptResult<(Data, URLResponse)> in
            let (body, answer) = try await policy.data(for: request, session: session)
            return NetworkRetryPolicy.outcome(body, answer)
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AllstarrServiceError.unavailable }
        connection.signInWatch?.note(status: http.statusCode)
        guard (200..<300).contains(http.statusCode) else {
            throw AllstarrServiceError.response(status: http.statusCode, data: data)
        }
        return data
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try JSONDecoder().decode(Value.self, from: data)
    }
}
