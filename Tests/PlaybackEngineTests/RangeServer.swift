import Foundation

/// A URLProtocol that serves registered files with HTTP range support, standing in for Jellyfin.
///
/// `stallAfter` makes a request that starts at byte 0 deliver only that many bytes and then hang,
/// like a slow connection, so tests can prove that a seek fetches its own range instead of
/// waiting for the download to get there. `holdsFills` leaves the requests for a bounded range,
/// which fill the gaps a seek skipped, unanswered until `releaseFills`, so those gaps stay empty;
/// `failsFills` drops that many of them first, like a dead zone. `leavesOpen` sends every byte but
/// never ends the response, like a server that keeps the connection open after the song, and
/// `holdsLaterRequests` answers only the first request, so any other one waits forever, and
/// `dropsAfter` fails the request from byte 0 after that many bytes, like a lost signal. A request
/// without a `Range` header gets the whole file as a plain 200, as from a real server.
/// `openConnections` counts the requests still running: neither finished nor cancelled.
final class RangeServer: URLProtocol, @unchecked Sendable {
    struct File {
        var data: Data
        var stallAfter: Int?
        var holdsFills = false
        var failsFills = 0
        var leavesOpen = false
        var holdsLaterRequests = false
        var dropsAfter: Int?
        /// Sent as `X-Allstarr-Provider` on every answer, as Allstarr does for a streaming service's song.
        var provider: String?
    }

    private enum State { case open, finished, stopped }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: File] = [:]
    nonisolated(unsafe) private static var servedRanges: [String: [Int]] = [:]
    nonisolated(unsafe) private static var rangeHeaders: [String: [String]] = [:]
    nonisolated(unsafe) private static var heldFills: [String: [RangeServer]] = [:]
    nonisolated(unsafe) private static var open: [String: Int] = [:]
    nonisolated(unsafe) private static var cancelled: [String: Int] = [:]

    private let loadingLock = NSLock()
    // Guarded by `loadingLock`.
    private var state = State.open

    static func register(
        _ data: Data, path: String, stallAfter: Int? = nil, holdsFills: Bool = false, failsFills: Int = 0,
        leavesOpen: Bool = false, holdsLaterRequests: Bool = false, dropsAfter: Int? = nil, provider: String? = nil
    ) -> URL {
        lock.withLock {
            files[path] = File(
                data: data, stallAfter: stallAfter, holdsFills: holdsFills, failsFills: failsFills,
                leavesOpen: leavesOpen, holdsLaterRequests: holdsLaterRequests, dropsAfter: dropsAfter,
                provider: provider
            )
            servedRanges[path] = []
            rangeHeaders[path] = []
            heldFills[path] = []
            open[path] = 0
            cancelled[path] = 0
        }
        return URL(string: "https://music.test\(path)")!
    }

    /// Start offsets of every request made for `path`.
    static func requestedOffsets(_ path: String) -> [Int] {
        lock.withLock { servedRanges[path] ?? [] }
    }

    /// The `Range` header of every request made for `path`.
    static func requestedRanges(_ path: String) -> [String] {
        lock.withLock { rangeHeaders[path] ?? [] }
    }

    /// Requests for `path` still running: neither finished by the server nor cancelled by the client.
    static func openConnections(_ path: String) -> Int {
        lock.withLock { open[path] ?? 0 }
    }

    /// Requests for `path` the client cancelled before they finished.
    static func cancellations(_ path: String) -> Int {
        lock.withLock { cancelled[path] ?? 0 }
    }

    /// Fill requests waiting for `releaseFills`.
    static func heldFillCount(_ path: String) -> Int {
        lock.withLock { heldFills[path]?.count ?? 0 }
    }

    /// Answers the held fill requests, and the ones after them.
    static func releaseFills(_ path: String) {
        let held = lock.withLock { () -> [RangeServer] in
            files[path]?.holdsFills = false
            defer { heldFills[path] = [] }
            return heldFills[path] ?? []
        }
        for request in held { request.respond() }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RangeServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "music.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let path = url.path()
        let range = requestedRange
        let decision = Self.lock.withLock { () -> (File?, held: Bool, fails: Bool) in
            guard var file = Self.files[path] else { return (nil, false, false) }
            let isLater = !(Self.rangeHeaders[path] ?? []).isEmpty
            Self.servedRanges[path, default: []].append(range.start)
            Self.rangeHeaders[path, default: []].append(request.value(forHTTPHeaderField: "Range") ?? "")
            Self.open[path, default: 0] += 1
            if file.holdsLaterRequests, isLater { return (file, true, false) }
            guard range.end != nil else { return (file, false, false) }
            if file.failsFills > 0 {
                file.failsFills -= 1
                Self.files[path] = file
                return (file, false, true)
            }
            if file.holdsFills { Self.heldFills[path, default: []].append(self) }
            return (file, file.holdsFills, false)
        }
        guard decision.0 != nil else {
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            finish()
            return
        }
        if decision.fails {
            guard end(as: .finished) else { return }
            // A generic error, so CFNetwork doesn't retry the request on its own.
            client.urlProtocol(self, didFailWithError: NSError(domain: "RangeServer", code: 1))
            return
        }
        // A held request stalls until released or cancelled.
        if !decision.held { respond() }
    }

    override func stopLoading() {
        _ = end(as: .stopped)
    }

    // The request's first byte and, for a bounded range, its last.
    private var requestedRange: (start: Int, end: Int?) {
        guard let range = request.value(forHTTPHeaderField: "Range"),
            let value = range.split(separator: "=").last
        else { return (0, nil) }
        let bounds = value.split(separator: "-", omittingEmptySubsequences: false)
        return (bounds.first.flatMap { Int($0) } ?? 0, bounds.count > 1 ? Int(bounds[1]) : nil)
    }

    private var isStopped: Bool { loadingLock.withLock { state != .open } }

    // Leaves the open state once, counting a cancellation; false if it already had.
    private func end(as next: State) -> Bool {
        let ended = loadingLock.withLock { () -> Bool in
            guard state == .open else { return false }
            state = next
            return true
        }
        guard ended, let path = request.url?.path() else { return ended }
        Self.lock.withLock {
            Self.open[path, default: 1] -= 1
            if next == .stopped { Self.cancelled[path, default: 0] += 1 }
        }
        return true
    }

    private func finish() {
        guard end(as: .finished) else { return }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func respond() {
        guard let url = request.url, let client, !isStopped,
            let file = Self.lock.withLock({ Self.files[url.path()] })
        else { return }
        let total = file.data.count
        let start = requestedRange.start
        let last = min(requestedRange.end ?? total - 1, total - 1)
        let ranged = request.value(forHTTPHeaderField: "Range") != nil
        var headers = ["Content-Length": "\(last + 1 - start)", "Accept-Ranges": "bytes"]
        if ranged { headers["Content-Range"] = "bytes \(start)-\(last)/\(total)" }
        if let provider = file.provider { headers["X-Allstarr-Provider"] = provider }
        let response = HTTPURLResponse(
            url: url, statusCode: ranged ? 206 : 200, httpVersion: "HTTP/1.1", headerFields: headers
        )!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        let drops = start == 0 ? file.dropsAfter : nil
        let end = (start == 0 ? file.stallAfter ?? drops : nil).map { min($0, last + 1) } ?? last + 1
        var offset = start
        while offset < end, !isStopped {
            let chunk = min(32 * 1024, end - offset)
            client.urlProtocol(self, didLoad: file.data.subdata(in: offset..<(offset + chunk)))
            offset += chunk
        }
        if drops != nil, end < last + 1 {
            guard self.end(as: .finished) else { return }
            client.urlProtocol(self, didFailWithError: NSError(domain: "RangeServer", code: 2))
        } else if end == last + 1, !file.leavesOpen {
            finish()
        }
        // Otherwise stall until the client cancels this request.
    }
}
