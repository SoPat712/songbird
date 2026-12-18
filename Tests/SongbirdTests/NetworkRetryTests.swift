import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct NetworkRetryPolicyTests {
    @Test func pausesGrowFromFourTenthsOfASecondAndStopAfterThreeTries() throws {
        let policy = NetworkRetryPolicy.standard
        #expect(isAbout(try #require(policy.delay(afterAttempt: 1, elapsed: 0, random: 0.5)), 0.4))
        #expect(isAbout(try #require(policy.delay(afterAttempt: 2, elapsed: 0.5, random: 0.5)), 1.6))
        #expect(policy.delay(afterAttempt: 3, elapsed: 2, random: 0.5) == nil)
        #expect(NetworkRetryPolicy.never.delay(afterAttempt: 1, elapsed: 0, random: 0.5) == nil)
    }

    @Test func jitterSpreadsEachPauseByAFifthEitherWay() throws {
        let policy = NetworkRetryPolicy.standard
        #expect(isAbout(try #require(policy.delay(afterAttempt: 1, elapsed: 0, random: 0)), 0.32))
        #expect(isAbout(try #require(policy.delay(afterAttempt: 1, elapsed: 0, random: 1)), 0.48))
        #expect(isAbout(try #require(policy.delay(afterAttempt: 2, elapsed: 0, random: 0)), 1.28))
        #expect(isAbout(try #require(policy.delay(afterAttempt: 2, elapsed: 0, random: 7)), 1.92))
    }

    @Test func retryAfterIsHonouredUnlessItAsksForTooLong() throws {
        let policy = NetworkRetryPolicy.standard
        #expect(isAbout(try #require(policy.delay(afterAttempt: 1, elapsed: 0, retryAfter: 3, random: 0.5)), 3))
        // A Retry-After shorter than the backoff never shortens it.
        #expect(isAbout(try #require(policy.delay(afterAttempt: 1, elapsed: 0, retryAfter: 0, random: 0.5)), 0.4))
        #expect(policy.delay(afterAttempt: 1, elapsed: 0, retryAfter: 6, random: 0.5) == nil)
    }

    @Test func noRetryStartsPastTheWindow() throws {
        let policy = NetworkRetryPolicy.standard
        #expect(isAbout(try #require(policy.delay(afterAttempt: 1, elapsed: 19.5, random: 0.5)), 0.4))
        #expect(policy.delay(afterAttempt: 1, elapsed: 19.8, random: 0.5) == nil)
        // A timeout after a minute isn't repeated.
        #expect(policy.delay(afterAttempt: 1, elapsed: 60, random: 0.5) == nil)
    }

    @Test func onlyReadsAreSentTwice() {
        for method in ["GET", "get", "HEAD"] { #expect(NetworkRetryPolicy.isIdempotent(method)) }
        for method in ["POST", "DELETE", "PUT", "PATCH"] { #expect(!NetworkRetryPolicy.isIdempotent(method)) }
    }

    @Test func passingNetworkTroubleIsRetriedAndEverythingElseIsNot() {
        for code: URLError.Code in [
            .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
        ] {
            #expect(NetworkRetryPolicy.isTransient(URLError(code)))
        }
        for code: URLError.Code in [
            .cancelled, .notConnectedToInternet, .badServerResponse, .userAuthenticationRequired, .badURL,
        ] {
            #expect(!NetworkRetryPolicy.isTransient(URLError(code)))
        }
        #expect(
            NetworkRetryPolicy.isTransient(NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)))
        #expect(!NetworkRetryPolicy.isTransient(CancellationError()))
        #expect(!NetworkRetryPolicy.isTransient(TransportSecurityError.insecureHTTP(host: "music.example.com")))
        for status in [429, 502, 503, 504] { #expect(NetworkRetryPolicy.isTransient(status: status)) }
        for status in [200, 304, 400, 401, 403, 404, 500] { #expect(!NetworkRetryPolicy.isTransient(status: status)) }
    }

    @Test func retryAfterReadsSecondsAndHTTPDates() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        #expect(NetworkRetryPolicy.retryAfter("3") == 3)
        #expect(NetworkRetryPolicy.retryAfter(" 2 ") == 2)
        #expect(NetworkRetryPolicy.retryAfter("-1") == nil)
        #expect(NetworkRetryPolicy.retryAfter("soon") == nil)
        #expect(NetworkRetryPolicy.retryAfter(nil) == nil)
        // 1_000_000_000 is Sun, 09 Sep 2001 01:46:40 GMT.
        #expect(NetworkRetryPolicy.retryAfter("Sun, 09 Sep 2001 01:46:44 GMT", now: now) == 4)
        #expect(NetworkRetryPolicy.retryAfter("Sun, 09 Sep 2001 01:46:00 GMT", now: now) == 0)
    }

    @Test func aDroppedConnectionIsTriedAgainUntilItAnswers() async throws {
        let log = RetryTestLog()
        let value = try await NetworkRetryPolicy.standard.run(sleep: { log.pause($0) }, random: { 0.5 }) {
            attempt -> NetworkAttemptResult<Int> in
            log.attempt()
            if attempt < 3 { throw URLError(.networkConnectionLost) }
            return .answer(attempt)
        }
        #expect(value == 3)
        #expect(log.attempts == 3)
        #expect(log.pauses.count == 2)
        #expect(log.pauses.first.map { isAbout($0, 0.4) } == true)
        #expect(log.pauses.last.map { isAbout($0, 1.6) } == true)
    }

    @Test func aRequestsOwnFailureIsThrownAtOnce() async {
        let log = RetryTestLog()
        await #expect(throws: URLError(.userAuthenticationRequired)) {
            try await NetworkRetryPolicy.standard.run(sleep: { log.pause($0) }, random: { 0.5 }) {
                _ -> NetworkAttemptResult<Int> in
                log.attempt()
                throw URLError(.userAuthenticationRequired)
            }
        }
        #expect(log.attempts == 1)
        #expect(log.pauses.isEmpty)
    }

    @Test func aServerThatStaysBusyHasItsLastAnswerPassedOn() async throws {
        let log = RetryTestLog()
        let value = try await NetworkRetryPolicy.standard.run(sleep: { log.pause($0) }, random: { 0.5 }) {
            attempt -> NetworkAttemptResult<Int> in
            log.attempt()
            return .busy(attempt, retryAfter: nil)
        }
        #expect(value == 3)
        #expect(log.attempts == 3)
    }

    @Test func aLongRetryAfterIsPassedOnWithoutWaiting() async throws {
        let log = RetryTestLog()
        let value = try await NetworkRetryPolicy.standard.run(sleep: { log.pause($0) }, random: { 0.5 }) {
            attempt -> NetworkAttemptResult<Int> in
            log.attempt()
            return .busy(attempt, retryAfter: 60)
        }
        #expect(value == 1)
        #expect(log.attempts == 1)
        #expect(log.pauses.isEmpty)
    }

    @Test func aCancelledCallerIsNeverTriedAgain() async {
        let log = RetryTestLog()
        let task = Task {
            try await NetworkRetryPolicy.standard.run(sleep: { log.pause($0) }, random: { 0.5 }) {
                _ -> NetworkAttemptResult<Int> in
                log.attempt()
                withUnsafeCurrentTask { task in
                    if let task { task.cancel() }
                }
                throw URLError(.timedOut)
            }
        }
        await #expect(throws: URLError(.timedOut)) { try await task.value }
        #expect(log.attempts == 1)
        #expect(log.pauses.isEmpty)
    }
}

struct TransportRetryTests {
    /// The standard number of tries without the pauses, so tests don't sleep.
    private static let immediate = NetworkRetryPolicy(baseDelay: 0, maximumRetryAfter: 0)

    @Test func theAppsSessionRetriesReadsAndATestTransportSeesEachRequestOnce() {
        let policy = TransportSecurityPolicy()
        #expect(TransportSecurityClientTransport(policy: policy, transport: URLSessionTransport()).retries == .standard)
        #expect(
            TransportSecurityClientTransport(policy: policy, transport: RetryTestTransport(failures: [])).retries
                == .never)
    }

    @Test func aReadIsTriedAgainAfterABusyServerAndAFailedConnection() async throws {
        let log = RetryTestLog()
        let server = ServerTestSession { request in
            let attempt = log.attempt()
            let url = try #require(request.url)
            if attempt == 1 {
                return (
                    try #require(
                        HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: ["Retry-After": "0"])
                    ), Data()
                )
            }
            if attempt == 2 { throw URLError(.cannotConnectToHost) }
            let ok = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            return (ok, Data("[]".utf8))
        }
        let transport = TransportSecurityClientTransport(
            policy: TransportSecurityPolicy(),
            transport: URLSessionTransport(configuration: .init(session: server.session)),
            retries: Self.immediate
        )
        let (response, body) = try await transport.send(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/Users/Public"),
            body: nil, baseURL: server.address, operationID: "getPublicUsers"
        )
        #expect(response.status.code == 200)
        #expect(try await Data(collecting: try #require(body), upTo: 1_024) == Data("[]".utf8))
        #expect(log.attempts == 3)
    }

    @Test(arguments: [HTTPRequest.Method.post, .delete])
    func aChangeIsSentOnceEvenWhenTheServerIsBusy(method: HTTPRequest.Method) async throws {
        let log = RetryTestLog()
        let server = ServerTestSession { request in
            log.attempt()
            let url = try #require(request.url)
            return (
                try #require(HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)), Data()
            )
        }
        let transport = TransportSecurityClientTransport(
            policy: TransportSecurityPolicy(),
            transport: URLSessionTransport(configuration: .init(session: server.session)),
            retries: Self.immediate
        )
        let (response, _) = try await transport.send(
            HTTPRequest(method: method, scheme: nil, authority: nil, path: "/Sessions/Playing"),
            body: nil, baseURL: server.address, operationID: "reportPlaybackStart"
        )
        #expect(response.status.code == 503)
        #expect(log.attempts == 1)
    }

    @Test(arguments: [401, 403, 404, 500])
    func aRefusedOrMissingReadIsAskedForOnce(status: Int) async throws {
        let log = RetryTestLog()
        let server = ServerTestSession { request in
            log.attempt()
            let url = try #require(request.url)
            return (
                try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)), Data()
            )
        }
        let transport = TransportSecurityClientTransport(
            policy: TransportSecurityPolicy(),
            transport: URLSessionTransport(configuration: .init(session: server.session)),
            retries: Self.immediate
        )
        let (response, _) = try await transport.send(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/Items"),
            body: nil, baseURL: server.address, operationID: "getItems"
        )
        #expect(response.status.code == status)
        #expect(log.attempts == 1)
    }

    @Test func aSuppliedTransportRetriesWhenAsked() async throws {
        let inner = RetryTestTransport(failures: [URLError(.timedOut), URLError(.networkConnectionLost)])
        let transport = TransportSecurityClientTransport(
            policy: TransportSecurityPolicy(), transport: inner, retries: Self.immediate
        )
        let (response, _) = try await transport.send(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/Items"),
            body: nil, baseURL: try #require(URL(string: "https://music.example.test")), operationID: "getItems"
        )
        #expect(response.status.code == 200)
        #expect(await inner.sent == 3)
    }

    @Test func allstarrReadsRetryAndItsChangesDoNot() async throws {
        struct Stats: Decodable, Sendable { let plays: Int }
        let log = RetryTestLog()
        let server = ServerTestSession { request in
            let attempt = log.attempt()
            let url = try #require(request.url)
            if request.httpMethod == "POST" || attempt == 1 {
                return (
                    try #require(HTTPURLResponse(url: url, statusCode: 502, httpVersion: nil, headerFields: nil)),
                    Data()
                )
            }
            let ok = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            return (ok, Data(#"{"plays":7}"#.utf8))
        }
        let connection = JellyfinConnection(
            baseURL: server.address, authorization: "authorization", deviceId: "device", userId: "user",
            isAllstarr: true
        )
        let client = AllstarrJSONClient(connection: connection, session: server.session)
        let stats = try await client.get("allstarr/v1/me/stats", as: Stats.self)
        #expect(stats.plays == 7)
        #expect(log.attempts == 2)

        await #expect(throws: AllstarrServiceError.self) { try await client.post("allstarr/v1/me/cancel") }
        #expect(log.attempts == 3)
    }
}

private func isAbout(_ value: TimeInterval, _ expected: TimeInterval) -> Bool {
    abs(value - expected) < 0.000_001
}

/// Counts tries and records pauses from any thread.
private final class RetryTestLog: Sendable {
    private let state = Mutex<(attempts: Int, pauses: [TimeInterval])>((0, []))

    var attempts: Int { state.withLock { $0.attempts } }
    var pauses: [TimeInterval] { state.withLock { $0.pauses } }

    @discardableResult
    func attempt() -> Int {
        state.withLock {
            $0.attempts += 1
            return $0.attempts
        }
    }

    func pause(_ seconds: TimeInterval) {
        state.withLock { $0.pauses.append(seconds) }
    }
}

/// Throws each of `failures` in turn, then answers 200.
private actor RetryTestTransport: ClientTransport {
    private var failures: [any Error]
    private(set) var sent = 0

    init(failures: [any Error]) {
        self.failures = failures
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        sent += 1
        if !failures.isEmpty { throw failures.removeFirst() }
        return (HTTPResponse(status: .ok), HTTPBody(Data("[]".utf8)))
    }
}
