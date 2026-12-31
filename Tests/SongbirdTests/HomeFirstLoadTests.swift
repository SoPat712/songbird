import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import Testing

@MainActor
@Suite(.patientLimit)
struct HomeFirstLoadTests {
    /// By how many items each asks for: Recently played, the most played songs, the newest albums, the count of songs, the
    /// favorites, and the songs played last and longest ago.
    private static let limits = ["10": 1, "200": 1, "12": 1, "0": 1, "1": 1, "50": 2]
    private static let firstRequests = 7

    @Test func viewJoinsEarlyLoadAndPlainJellyfinKeepsEverySection() async throws {
        let transport = HomeFirstLoadTransport()
        let firstLoad = HomeFirstLoad()
        let model = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: firstLoad)
        let connection = homeFirstConnection(userID: "listener")
        let source = HomeSourceID(accountID: nil, connection: connection)
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-03T12:00:00Z"))
        await model.prepare(connection: connection, source: source)
        model.startFirstLoad(now: now)
        await transport.waitForRequests(Self.firstRequests)

        var viewFinished = false
        let view = Task {
            await model.load(connection: connection, source: source, now: now)
            viewFinished = true
        }
        // A second waiter must still be waiting for fresh sections, even though the request already started.
        await Task.yield()
        #expect(!viewFinished)
        #expect(model.isLoading)
        await transport.release()
        await view.value
        await model.load(connection: connection, source: source, now: now.addingTimeInterval(1))

        let requests = await transport.requests
        let queries = try requests.map(homeFirstQuery)
        for (limit, count) in Self.limits {
            #expect(queries.filter { $0["limit"] == limit }.count == count, "\(limit)")
        }
        #expect(queries.filter { $0["ids"] != nil }.count == 1)
        #expect(model.feed?.madeForYou.count == 1)
        #expect(model.feed?.jumpBackIn.count == 1)
        #expect(model.feed?.recentlyPlayed.count == 8)
        #expect(model.loadingSections.isEmpty)
        #expect(!model.isLoading && !model.hasError)
    }

    @Test(arguments: [false, true])
    func accountOrSourceChangeCancelsEarlyRequestsAndLoadsReplacement(keepsAccount: Bool) async throws {
        let transport = HomeFirstLoadTransport()
        let model = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: HomeFirstLoad()
        )
        let oldConnection = homeFirstConnection(userID: "old")
        let oldSource = HomeSourceID(accountID: UUID(), connection: oldConnection)
        await model.prepare(connection: oldConnection, source: oldSource)
        model.startFirstLoad()
        await transport.waitForRequests(Self.firstRequests)

        let connection = homeFirstConnection(userID: "new")
        let source = HomeSourceID(accountID: keepsAccount ? oldSource.accountID : UUID(), connection: connection)
        await model.prepare(connection: connection, source: source)
        model.startFirstLoad()
        let view = Task { await model.load(connection: connection, source: source) }
        await transport.waitForRequests(2 * Self.firstRequests)
        await transport.waitForCancellations(Self.firstRequests)
        await transport.release()
        await view.value

        #expect(model.source == source)
        #expect(model.feed?.recentlyPlayed.map(\.id).allSatisfy { $0.hasPrefix("new-") } == true)
        #expect(model.feed?.recentlyPlayed.count == 8)
        let queries = try await transport.requests.map(homeFirstQuery)
        for listener in ["old", "new"] {
            for (limit, count) in Self.limits {
                #expect(queries.filter { $0["userid"] == listener && $0["limit"] == limit }.count == count, "\(limit)")
            }
        }
    }

    @Test func homeRequestsStartWhileOtherPreparationIsSuspended() async {
        let transport = HomeFirstLoadTransport()
        let model = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: HomeFirstLoad()
        )
        let connection = homeFirstConnection(userID: "listener")
        let source = HomeSourceID(accountID: nil, connection: connection)
        await model.prepare(connection: connection, source: source)
        model.startFirstLoad()

        let preparation = HomePreparationGate()
        async let library: Void = preparation.prepare()
        async let forYou: Void = preparation.prepare()
        async let downloads: Void = preparation.prepare()
        await preparation.waitUntilStarted(3)
        await transport.waitForRequests(Self.firstRequests)
        #expect(await preparation.finished == 0)
        await preparation.release()
        _ = await (library, forYou, downloads)
        await transport.release()
        await model.load(connection: connection, source: source)
    }

    @Test func widgetWaitIsReleasedByHomeCompletion() async {
        let firstLoad = HomeFirstLoad()
        let accountID = UUID()
        let connection = homeFirstConnection(userID: "listener")
        let source = HomeSourceID(accountID: accountID, connection: connection)
        let transport = HomeFirstLoadTransport()
        let model = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: firstLoad)
        await model.prepare(connection: connection, source: source)
        model.startFirstLoad()
        await transport.waitForRequests(Self.firstRequests)
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        let widget = Task {
            await firstLoad.wait(accountID: accountID, address: connection.baseURL, until: deadline)
        }
        await transport.release()
        await model.load(connection: connection, source: source)
        await widget.value
        #expect(ContinuousClock.now < deadline)
    }

    @Test func widgetWaitHasADeadlineAndCanBeCancelled() async {
        let firstLoad = HomeFirstLoad()
        let accountID = UUID()
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(20))
        await firstLoad.wait(accountID: accountID, address: nil, until: deadline)
        #expect(ContinuousClock.now >= deadline)
        let waiting = Task {
            await firstLoad.wait(accountID: accountID, address: nil, until: .now.advanced(by: .seconds(30)))
        }
        waiting.cancel()
        await waiting.value
    }
}

private func homeFirstConnection(userID: String) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
        deviceId: "device", userId: userID, isAllstarr: false
    )
}

private func homeFirstQuery(_ request: HTTPRequest) throws -> [String: String] {
    let path = try #require(request.path)
    let components = try #require(URLComponents(string: "https://music.example" + path))
    return Dictionary((components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }) { "\($0),\($1)" }
}

private actor HomeFirstLoadTransport: ClientTransport {
    private(set) var requests: [HTTPRequest] = []
    private var isHolding = true
    private var pending: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var requestWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var cancellations = 0
    private var cancellationWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(operationID == "GetItems")
        requests.append(request)
        let ready = requestWaiters.filter { requests.count >= $0.0 }
        requestWaiters.removeAll { requests.count >= $0.0 }
        for waiter in ready { waiter.1.resume() }
        if isHolding {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        recordCancellation()
                    } else {
                        pending[id] = continuation
                    }
                }
            } onCancel: {
                Task { await self.cancel(id) }
            }
        }
        try Task.checkCancellation()
        let query = try homeFirstQuery(request)
        let listener = query["userid"] ?? "listener"
        let json: String
        if query["ids"] != nil {
            json = #"{"Items":[{"Id":"\#(listener)-album","Type":"MusicAlbum","Name":"Album"}]}"#
        } else {
            let songs = (0..<8).map {
                #"{"Id":"\#(listener)-song-\#($0)","Type":"Audio","Name":"Song","AlbumId":"\#(listener)-album","UserData":{"PlayCount":10,"LastPlayedDate":"2026-11-02T12:00:00Z"}}"#
            }.joined(separator: ",")
            json = "{\"Items\":[\(songs)]}"
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }

    func waitForRequests(_ count: Int) async {
        if requests.count < count { await withCheckedContinuation { requestWaiters.append((count, $0)) } }
    }

    func waitForCancellations(_ count: Int) async {
        if cancellations < count { await withCheckedContinuation { cancellationWaiters.append((count, $0)) } }
    }

    func release() {
        isHolding = false
        let continuations = Array(pending.values)
        pending.removeAll()
        for continuation in continuations { continuation.resume() }
    }

    private func cancel(_ id: UUID) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: CancellationError())
        recordCancellation()
    }

    private func recordCancellation() {
        cancellations += 1
        let ready = cancellationWaiters.filter { cancellations >= $0.0 }
        cancellationWaiters.removeAll { cancellations >= $0.0 }
        for waiter in ready { waiter.1.resume() }
    }
}

private actor HomePreparationGate {
    private(set) var finished = 0
    private var started = 0
    private var pending: [CheckedContinuation<Void, Never>] = []
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func prepare() async {
        started += 1
        let ready = startWaiters.filter { started >= $0.0 }
        startWaiters.removeAll { started >= $0.0 }
        for waiter in ready { waiter.1.resume() }
        await withCheckedContinuation { pending.append($0) }
        finished += 1
    }

    func waitUntilStarted(_ count: Int) async {
        if started < count { await withCheckedContinuation { startWaiters.append((count, $0)) } }
    }

    func release() {
        let continuations = pending
        pending.removeAll()
        for continuation in continuations { continuation.resume() }
    }
}
