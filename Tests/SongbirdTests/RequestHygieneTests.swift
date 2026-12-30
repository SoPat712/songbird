import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

/// allstarr measured Songbird sending bursts of requests it cancelled and sent again, and details for the same rows
/// over and over. These count what reaches the server.
@MainActor
@Suite(.patientLimit)
struct RequestHygieneTests {
    @Test func aScrolledListAsksForDetailsOncePerWindow() async throws {
        let transport = HygieneTransport()
        let store = ItemFactsStore(service: hygieneService(transport))
        let windows = HygieneWindows()
        store.detailsWait = { _ in await windows.wait() }

        // Three rows show each frame, and the server answers faster than the rows arrive.
        for frame in 0..<10 {
            store.request((0..<3).map { "row-\(frame * 3 + $0)" })
            await store.settleDetails()
        }
        await windows.end()
        try await waitForFacts(store, (0..<30).map { "row-\($0)" })
        var requests = await transport.requests(for: "tracksFacts")
        #expect(requests.count == 1)
        #expect(requests.first?.ids.count == 30)

        // The next screenful is one more request, and a long one is split at the server's limit of 100.
        for frame in 0..<10 {
            store.request((0..<25).map { "next-\(frame * 25 + $0)" })
            await store.settleDetails()
        }
        await windows.end()
        try await waitForFacts(store, (0..<250).map { "next-\($0)" })
        requests = await transport.requests(for: "tracksFacts")
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { $0.ids.count <= 100 })
        #expect(Set(requests.dropFirst().flatMap(\.ids)).count == 250)
    }

    @Test func aReconnectKeepsDetailsThatAreStillOnTheirWay() async throws {
        let transport = HygieneTransport()
        let store = ItemFactsStore(service: hygieneService(transport))
        store.request(["loaded"])
        try await waitForFacts(store, ["loaded"])
        await transport.close()
        store.request(["on-the-way", "also-on-the-way"])
        await transport.waitForRequests(2)

        await store.receive(.resync)
        await transport.open()
        try await waitForFacts(store, ["on-the-way", "also-on-the-way"])
        await store.finishDetails()

        let asked = await transport.requests(for: "tracksFacts").flatMap(\.ids)
        // A reconnect may have missed events, so the song loaded before it loads again; answers still on
        // their way were asked for after the gap and are current.
        #expect(asked.filter { $0 == "loaded" }.count == 2)
        #expect(asked.filter { $0 == "on-the-way" }.count == 1)
        #expect(asked.filter { $0 == "also-on-the-way" }.count == 1)
    }

    @Test func aReconnectReloadsOnlyThePlayingSongsLyricsSources() async throws {
        let transport = HygieneTransport()
        let store = ItemFactsStore(service: hygieneService(transport))
        let songs = (0..<5).map { "song-\($0)" }
        for song in songs { await store.loadSupplemental(for: song) }
        store.setCurrentItem(songs[0])
        #expect(await transport.requests(for: "getLyricsSources").count == 5)

        await store.receive(.resync)
        await transport.waitForRequests(operation: "getLyricsSources", count: 6)
        await store.finishSupplemental()
        await store.finishDetails()

        let sources = await transport.requests(for: "getLyricsSources")
        #expect(sources.count == 6)
        #expect(sources.last?.path.contains(songs[0]) == true)
    }

    @Test func aStreamThatReconnectsAtOnceReloadsNothing() async throws {
        // The first connection drops right after its ready frame; the second carries a marker and stays open.
        let stream = HygieneEventServer { number in
            number == 1
                ? .init(frames: "event: ready\ndata: {}\n\n", waitsForOpen: false, closes: true)
                : .init(
                    frames: "event: ready\ndata: {}\n\nevent: playback.updated\ndata: {\"itemId\":\"marker\"}\n\n",
                    waitsForOpen: false)
        }
        let events = AllstarrEvents(
            service: hygieneService(HygieneTransport(), connection: stream.connection), session: stream.session
        )
        let delivered = events.events()
        events.start()
        var received: [AllstarrEvent] = []
        for await event in delivered {
            if event == .playbackUpdated(itemId: "marker") { break }
            received.append(event)
        }
        events.stop()

        #expect(stream.connections == 2)
        // Neither ready frame follows a gap long enough to have missed anything, so nothing reloads.
        #expect(received.isEmpty)
    }

    @Test func aBriefTripOutOfTheAppKeepsTheEventStream() async throws {
        let transport = HygieneTransport()
        let stream = HygieneEventServer(answering: transport)
        let store = ItemFactsStore(
            service: hygieneService(transport, connection: stream.connection, session: stream.session),
            eventsSession: stream.session
        )
        store.request(["marker"])
        try await waitForFacts(store, ["marker"])
        store.setActive(true)
        await stream.waitForConnections(1)

        // Control Center, a banner or the app switcher: Songbird is inactive for a moment.
        store.setActive(false)
        store.setActive(true)
        await stream.open()
        // The stream's marker event reloads one song; once it has, the stream has been read.
        await transport.waitForRequests { requests in
            requests.filter { $0.ids.contains("marker") }.count >= 2
        }

        #expect(stream.connections == 1)
        #expect(stream.cancellations == 0)
        store.setActive(false)
    }

    @Test func leavingTheAppForLongerClosesTheStreamAndReopensItOnReturn() async throws {
        let stream = HygieneEventServer()
        let store = ItemFactsStore(
            service: hygieneService(HygieneTransport(), connection: stream.connection), eventsSession: stream.session
        )
        store.eventsStopDelay = .zero
        store.setActive(true)
        await stream.waitForConnections(1)

        store.setActive(false)
        await stream.waitForCancellations(1)
        store.setActive(true)
        await stream.waitForConnections(2)
        #expect(stream.cancellations == 1)
        store.setActive(false)
    }

    @Test func factsStayLoadedWhileTheEventStreamIsConnected() async throws {
        let transport = HygieneTransport()
        let stream = HygieneEventServer(answering: transport)
        let store = ItemFactsStore(
            service: hygieneService(transport, connection: stream.connection, session: stream.session),
            eventsSession: stream.session
        )
        let start = ContinuousClock.now
        store.clock = { start }
        store.request(["marker", "song"])
        try await waitForFacts(store, ["marker", "song"])
        store.setActive(true)
        await stream.open()
        // The stream's marker event reloads one song; once it has, the stream is connected.
        await transport.waitForRequests { requests in
            requests.filter { $0.ids.contains("marker") }.count >= 2
        }
        await store.finishDetails()

        // Events report every change while the stream is connected, so an hour later the song still isn't asked
        // for again.
        store.clock = { start.advanced(by: .seconds(3_600)) }
        store.request(["song"])
        #expect(store.detailsCompletion == nil)
        #expect(await transport.requests(for: "tracksFacts").flatMap(\.ids).filter { $0 == "song" }.count == 1)
        store.setActive(false)
    }

    @Test func withoutTheEventStreamFactsStillRefreshAfterTenMinutes() async throws {
        let transport = HygieneTransport()
        let store = ItemFactsStore(service: hygieneService(transport))
        let start = ContinuousClock.now
        store.clock = { start }
        store.request(["song"])
        try await waitForFacts(store, ["song"])
        await store.finishDetails()

        store.clock = { start.advanced(by: .seconds(599)) }
        store.request(["song"])
        #expect(store.detailsCompletion == nil)
        store.clock = { start.advanced(by: .seconds(601)) }
        store.request(["song"])
        #expect(store.detailsCompletion != nil)
    }

    /// The server matches a service's song moments after it is first shown and sends no event about it: its rows went on
    /// naming the service for the whole session.
    @Test func aSongWithoutAMatchIsAskedForAgainAfterHalfAMinute() async throws {
        let transport = HygieneTransport()
        let store = ItemFactsStore(service: hygieneService(transport))
        let start = ContinuousClock.now
        store.clock = { start }
        store.request(["ext-orbit-song-1"])
        try await waitForFacts(store, ["ext-orbit-song-1"])
        await store.finishDetails()
        #expect(store.unmatchedService(for: "ext-orbit-song-1")?.name == "Orbit")

        store.clock = { start.advanced(by: .seconds(29)) }
        store.request(["ext-orbit-song-1"])
        #expect(store.detailsCompletion == nil)
        store.clock = { start.advanced(by: .seconds(31)) }
        store.request(["ext-orbit-song-1"])
        #expect(store.detailsCompletion != nil)
    }

    /// Playing a song gives it a recording of its own; one that a single service has went by allstarr's mark from then on.
    @Test func aRecordingOneServiceHasAloneKeepsThatServicesName() async throws {
        let store = ItemFactsStore(service: hygieneService(HygieneTransport()))
        let ids = ["ext-orbit-song-1-linked", "ext-orbit-song-2-only-linked"]
        store.request(ids)
        try await waitForFacts(store, ids)
        #expect(store.unmatchedService(for: ids[0]) == nil)
        #expect(store.unmatchedService(for: ids[1])?.name == "Orbit")
    }

    /// An album on several services is allstarr's on its own page; Up Next named the service of the same songs.
    @Test func theSongsOfAJoinedAlbumNameNoServiceAnywhere() async throws {
        let store = ItemFactsStore(service: hygieneService(HygieneTransport()))
        store.request(["ext-orbit-song-1", "ext-orbit-song-2"])
        try await waitForFacts(store, ["ext-orbit-song-1", "ext-orbit-song-2"])
        store.join(["ext-orbit-song-1"])
        #expect(store.unmatchedService(for: "ext-orbit-song-1") == nil)
        #expect(store.unmatchedService(for: "ext-orbit-song-2")?.name == "Orbit")
    }

    @Test func aSongAllstarrDoesNotKnowHasNoAppearances() async throws {
        let transport = HygieneTransport(status: { $0 == "appearances" ? .notFound : .ok })
        let service = hygieneService(transport)
        let appearances = try await service.appearances(of: "ext-deezer-song-404")
        #expect(appearances.isEmpty)
        #expect(await transport.requests(for: "appearances").count == 1)
    }

    @Test func identicalReadsOnTheirWayShareOneRequest() async throws {
        let transport = HygieneTransport()
        await transport.close()
        // Home and For you each make their own service for the account, and ask for the same mixes.
        let home = hygieneService(transport)
        let forYou = hygieneService(transport)
        let first = Task { try await home.mixes(timeZoneId: "UTC") }
        let second = Task { try await forYou.mixes(timeZoneId: "UTC") }
        await AllstarrRequestFlights.shared.waitForWaiters(home.flightScope, operation: "mixes", count: 2)
        await transport.open()
        _ = try await first.value
        _ = try await second.value
        #expect(await transport.requests(for: "mixes").count == 1)

        // A different read is its own request.
        _ = try await home.mixes(timeZoneId: "Europe/Paris")
        #expect(await transport.requests(for: "mixes").count == 2)
    }

    @Test func aCancelledCallerStopsWaitingButLeavesTheRequestToTheOthers() async throws {
        let transport = HygieneTransport()
        await transport.close()
        let service = hygieneService(transport)
        let leaving = Task { try await service.releases() }
        let staying = Task { try await service.releases() }
        await AllstarrRequestFlights.shared.waitForWaiters(service.flightScope, operation: "releases", count: 2)
        leaving.cancel()
        // The cancelled caller stops waiting at once, before allstarr answers.
        await #expect(throws: CancellationError.self) { try await leaving.value }
        await transport.open()
        let inbox = try await staying.value
        #expect(inbox.releases.isEmpty && inbox.followedArtists.isEmpty)
        #expect(await transport.requests(for: "releases").count == 1)
        #expect(await transport.cancelled.isEmpty)
    }

    @Test func aReadNobodyWaitsForAnymoreIsCancelled() async throws {
        let transport = HygieneTransport()
        await transport.close()
        let service = hygieneService(transport)
        let caller = Task { try await service.appearances(of: "album") }
        await transport.waitForRequests(1)
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        await transport.waitForCancellations(1)
        #expect(await transport.cancelled == ["appearances"])

        // The next caller asks again rather than joining the cancelled request.
        await transport.open()
        #expect(try await service.appearances(of: "album").isEmpty)
        #expect(await transport.requests(for: "appearances").count == 2)
    }

    @Test func aStreamAwayLongEnoughToMissEventsReloads() async throws {
        let stream = HygieneEventServer { number in
            number == 1
                ? .init(frames: "event: ready\ndata: {}\n\n", waitsForOpen: false, closes: true)
                : .init(
                    frames: "event: ready\ndata: {}\n\nevent: playback.updated\ndata: {\"itemId\":\"marker\"}\n\n",
                    waitsForOpen: false)
        }
        let events = AllstarrEvents(
            service: hygieneService(HygieneTransport(), connection: stream.connection), session: stream.session
        )
        events.missedEventsThreshold = .zero
        let delivered = events.events()
        events.start()
        var received: [AllstarrEvent] = []
        for await event in delivered {
            if event == .playbackUpdated(itemId: "marker") { break }
            received.append(event)
        }
        events.stop()

        #expect(received == [.resync, .resync])
    }

    private func waitForFacts(_ store: ItemFactsStore, _ ids: [String]) async throws {
        while true {
            try Task.checkCancellation()
            let changes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let loaded = withObservationTracking {
                ids.allSatisfy { store.facts(for: $0) != nil }
            } onChange: {
                changes.continuation.yield(())
            }
            if loaded {
                changes.continuation.finish()
                return
            }
            var iterator = changes.stream.makeAsyncIterator()
            await iterator.next()
            changes.continuation.finish()
        }
    }
}

private func hygieneConnection(at address: URL) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: address,
        authorization: #"MediaBrowser Client="Songbird", DeviceId="hygiene-device", Token="hygiene-token""#,
        deviceId: "hygiene-device", userId: "hygiene-listener", isAllstarr: true
    )
}

/// Every feature these request tests are about. Playback stays off, whose retries would add requests these tests
/// don't count, and so do library additions: their list load would keep a finished test's store, and its event
/// stream, alive while it retries against a host that isn't there (LibraryAdditionsTests cover that load).
private let hygieneCapabilities = AllstarrCapabilities(
    serverVersion: "2", apiVersion: 2,
    features: Dictionary(
        uniqueKeysWithValues: AllstarrCapabilities.Feature.allCases
            .filter { ![.playback, .playbackRequestStatus, .libraryAdditions].contains($0) }
            .map { ($0.rawValue, true) })
)

/// A service whose generated-client calls reach `transport`, and whose own reads reach it through `session`
/// (its server's, unless another server forwards them).
private func hygieneService(
    _ transport: HygieneTransport, connection: JellyfinConnection? = nil, session: URLSession? = nil
) -> AllstarrService {
    AllstarrService(
        connection: connection ?? hygieneConnection(at: transport.server.address), capabilities: hygieneCapabilities,
        transport: transport, session: session ?? transport.server.session
    )
}

/// Ends each details window when the test says so; an early end is kept for the next wait.
private actor HygieneWindows {
    private var ended = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if ended > 0 {
            ended -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func end() {
        if waiters.isEmpty { ended += 1 } else { waiters.removeFirst().resume() }
    }
}

/// An allstarr server that records each request, answers when open, and notices when Songbird cancels one. The
/// generated client's calls come through `send`, the service's own reads through `server`; each is recorded by its
/// operation ("tracksFacts", "mixes", "releases" and "appearances" for those).
private actor HygieneTransport: ClientTransport {
    struct Request: Sendable {
        let operationID: String
        let path: String
        let ids: [String]
    }

    private final class Owner: @unchecked Sendable {
        private let lock = Mutex(())
        private weak var target: HygieneTransport?

        var transport: HygieneTransport? {
            get { lock.withLock { _ in target } }
            set { lock.withLock { _ in target = newValue } }
        }
    }

    nonisolated let server: ServerTestSession

    private(set) var all: [Request] = []
    private(set) var cancelled: [String] = []
    private var isOpen = true
    private var gate: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var requestWaiters: [(@Sendable ([Request]) -> Bool, CheckedContinuation<Void, Never>)] = []
    private var cancellationWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private let status: @Sendable (String) -> HTTPResponse.Status

    init(status: @escaping @Sendable (String) -> HTTPResponse.Status = { _ in .ok }) {
        self.status = status
        let owner = Owner()
        server = ServerTestSession { request in
            guard let transport = owner.transport else { throw URLError(.cancelled) }
            let (status, body) = try await transport.answer(request)
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                ))
            return (response, Data(body.utf8))
        }
        owner.transport = self
    }

    /// One of the service's own reads, named by its route.
    func answer(_ request: URLRequest) async throws -> (status: Int, body: String) {
        let url = try #require(request.url)
        let path = url.path(percentEncoded: false)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let ids = query.first { $0.name == "ids" }?.value?.split(separator: ",").map(String.init) ?? []
        let operationID =
            switch path {
            case _ where path.hasSuffix("/allstarr/v1/tracks/facts"): "tracksFacts"
            case _ where path.hasSuffix("/allstarr/v1/mixes"): "mixes"
            case _ where path.hasSuffix("/allstarr/v1/releases"): "releases"
            case _ where path.hasSuffix("/appearances"): "appearances"
            default: path
            }
        let status = try await record(Request(operationID: operationID, path: path, ids: ids))
        guard status == .ok else { return (Int(status.code), #"{"code":"not_found","error":"Unknown item."}"#) }
        return (200, Self.body(for: operationID, ids: ids))
    }

    func requests(for operationID: String) -> [Request] {
        all.filter { $0.operationID == operationID }
    }

    func close() { isOpen = false }

    func open() {
        isOpen = true
        for waiter in gate.values { waiter.resume() }
        gate = [:]
    }

    func waitForRequests(_ count: Int) async {
        await waitForRequests { $0.count >= count }
    }

    func waitForRequests(operation: String, count: Int) async {
        await waitForRequests { $0.filter { $0.operationID == operation }.count >= count }
    }

    func waitForRequests(_ condition: @escaping @Sendable ([Request]) -> Bool) async {
        guard !condition(all) else { return }
        await withCheckedContinuation { requestWaiters.append((condition, $0)) }
    }

    func waitForCancellations(_ count: Int) async {
        guard cancelled.count < count else { return }
        await withCheckedContinuation { cancellationWaiters.append((count, $0)) }
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let status = try await record(Request(operationID: operationID, path: request.path ?? "", ids: []))
        var response = HTTPResponse(status: status)
        response.headerFields[.contentType] = "application/json"
        guard status == .ok else {
            return (response, HTTPBody(Data(#"{"code":"not_found","error":"Unknown item."}"#.utf8)))
        }
        return (response, HTTPBody(Data(Self.body(for: operationID, ids: []).utf8)))
    }

    /// Records a request and waits while the server is closed; the status it is to be answered with.
    private func record(_ request: Request) async throws -> HTTPResponse.Status {
        let operationID = request.operationID
        all.append(request)
        let waiting = requestWaiters
        requestWaiters = []
        for (condition, continuation) in waiting {
            if condition(all) { continuation.resume() } else { requestWaiters.append((condition, continuation)) }
        }
        if !isOpen {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if isOpen || Task.isCancelled { continuation.resume() } else { gate[id] = continuation }
                }
            } onCancel: {
                Task { await self.cancel(id, operationID: operationID) }
            }
            try Task.checkCancellation()
        }
        return status(operationID)
    }

    private func cancel(_ id: UUID, operationID: String) {
        cancelled.append(operationID)
        gate.removeValue(forKey: id)?.resume()
        let ready = cancellationWaiters.filter { $0.0 <= cancelled.count }
        cancellationWaiters.removeAll { $0.0 <= cancelled.count }
        for (_, continuation) in ready { continuation.resume() }
    }

    private static func body(for operationID: String, ids: [String]) -> String {
        switch operationID {
        case "tracksFacts":
            return AllstarrTestServer.Reply.tracks(
                ids.map { id in
                    AllstarrTestServer.track(
                        id,
                        [
                            "isExternal": true, "explicit": false, "provider": ["id": "orbit", "name": "Orbit"],
                            "canonicalRecordingId": id.hasPrefix("ext-") && !id.hasSuffix("-linked")
                                ? NSNull() : "recording-\(id)",
                            "onlyAtProvider": id.hasSuffix("-only-linked") ? true : NSNull(),
                            "lyrics": ["available": true, "format": "line", "source": "server"],
                        ])
                }
            ).body
        case "getLyricsSources":
            return #"{"sources":[],"chosen":null,"revision":{"personal":null,"household":null}}"#
        case "getItemMatch":
            return
                #"{"state":"matched","confidence":0.98,"authority":"personal","current":null,"candidates":[],"revision":"match-1"}"#
        case "mixes":
            return #"{"mixes":[]}"#
        case "releases":
            return #"{"releases":[],"followedArtists":[]}"#
        case "appearances":
            return #"{"trackId":"album","songCount":0,"appearances":[]}"#
        default:
            return "{}"
        }
    }
}

/// allstarr's event stream, answered in memory. By default each connection waits until the test opens the
/// server, then sends the ready frame and a keep event for "marker", and stays open until Songbird closes it.
private final class HygieneEventServer: Sendable {
    struct Reply: Sendable {
        var frames =
            "event: ready\ndata: {}\n\nevent: keep.updated\ndata: {\"itemId\":\"marker\",\"state\":\"none\"}\n\n"
        var waitsForOpen = true
        var closes = false
    }

    let session: URLSession
    let address: URL
    private let box: HygieneEventBox

    /// `answering` takes the service's other reads (songs' facts), which go to the same address as the stream.
    init(answering transport: HygieneTransport? = nil, reply: @escaping @Sendable (Int) -> Reply = { _ in Reply() }) {
        address = URL(string: "https://\(UUID().uuidString.lowercased()).events.test")!
        box = HygieneEventBox(transport: transport, reply: reply)
        HygieneStreamProtocol.register(box, for: address.host()!)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HygieneStreamProtocol.self]
        session = URLSession(configuration: configuration)
    }

    deinit {
        session.endRequests()
        HygieneStreamProtocol.unregister(address.host()!)
    }

    var connections: Int { box.state.withLock { $0.connections } }
    var cancellations: Int { box.state.withLock { $0.cancellations } }

    var connection: JellyfinConnection {
        hygieneConnection(at: address)
    }

    func open() async { await box.gate.open() }
    func waitForConnections(_ count: Int) async { await box.wait { $0.connections >= count } }
    func waitForCancellations(_ count: Int) async { await box.wait { $0.cancellations >= count } }
}

private final class HygieneEventBox: Sendable {
    struct State {
        var connections = 0
        var cancellations = 0
        var waiters: [(@Sendable (State) -> Bool, CheckedContinuation<Void, Never>)] = []
    }

    let state = Mutex(State())
    let gate = HygieneGate()
    let transport: HygieneTransport?
    let reply: @Sendable (Int) -> HygieneEventServer.Reply

    init(transport: HygieneTransport?, reply: @escaping @Sendable (Int) -> HygieneEventServer.Reply) {
        self.transport = transport
        self.reply = reply
    }

    func connect() async throws -> HygieneEventServer.Reply {
        let number = update { state in
            state.connections += 1
            return state.connections
        }
        let reply = reply(number)
        if reply.waitsForOpen { try await gate.wait() }
        return reply
    }

    func cancelled() { update { $0.cancellations += 1 } }

    func wait(_ condition: @escaping @Sendable (State) -> Bool) async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state in
                if condition(state) { return true }
                state.waiters.append((condition, continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }

    @discardableResult
    private func update<Value: Sendable>(_ change: (inout State) -> Value) -> Value {
        let (value, ready) = state.withLock { state in
            let value = change(&state)
            let current = state
            let ready = current.waiters.filter { $0.0(current) }.map(\.1)
            state.waiters.removeAll { $0.0(current) }
            return (value, ready)
        }
        for continuation in ready { continuation.resume() }
        return value
    }
}

// URLSession owns request/client; `loading` guards each connection's task and whether its response ended.
private final class HygieneStreamProtocol: URLProtocol, @unchecked Sendable {
    private struct Loading {
        var task: Task<Void, Never>?
        var stopped = false
        var finished = false
    }

    private static let servers = Mutex<[String: HygieneEventBox]>([:])
    private let loading = Mutex(Loading())

    static func register(_ box: HygieneEventBox, for host: String) {
        servers.withLock { $0[host] = box }
    }

    static func unregister(_ host: String) {
        _ = servers.withLock { $0.removeValue(forKey: host) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(), let box = Self.servers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let request = request
        let task = Task { @Sendable [self] in
            do {
                if !url.path(percentEncoded: false).hasSuffix("/events") {
                    let transport = try #require(box.transport)
                    let (status, body) = try await transport.answer(request)
                    let response = HTTPURLResponse(
                        url: url, statusCode: status, httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data(body.utf8))
                    loading.withLock { $0.finished = true }
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                let reply = try await box.connect()
                try Task.checkCancellation()
                let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(reply.frames.utf8))
                if reply.closes {
                    loading.withLock { $0.finished = true }
                    client?.urlProtocolDidFinishLoading(self)
                }
            } catch {
                guard !Task.isCancelled else { return }
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
        loading.withLock {
            if $0.stopped { task.cancel() } else { $0.task = task }
        }
    }

    override func stopLoading() {
        let (task, wasOpen) = loading.withLock { loading in
            let wasOpen = !loading.stopped && !loading.finished
            loading.stopped = true
            let task = loading.task
            loading.task = nil
            return (task, wasOpen)
        }
        task?.cancel()
        if wasOpen, let host = request.url?.host(), let box = Self.servers.withLock({ $0[host] }) {
            box.cancelled()
        }
    }
}

/// Opens once for every waiter; a cancelled waiter throws.
private actor HygieneGate {
    private var isOpen = false
    private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if isOpen {
                    continuation.resume()
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func open() {
        isOpen = true
        for waiter in waiters.values { waiter.resume() }
        waiters = [:]
    }

    private func cancel(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}
