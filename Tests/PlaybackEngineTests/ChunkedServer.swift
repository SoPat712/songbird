import Foundation

/// Serves registered bodies in 8 KB chunks, optionally declaring a length and range support.
// `lock` guards the shared registry; `loadingLock` guards each instance's cancellation flag.
final class ChunkedServer: URLProtocol, @unchecked Sendable {
    struct Response {
        var data: Data
        var statusCode: Int
        var stallAfter: Int?
        var failAfter: Int?
        var declaresLength: Bool
        var acceptsRanges: Bool
        var dataAtStartTicks: [Int64: Data]
        var statesStart: Bool
    }

    private static let lock = NSLock()
    // Guarded by `lock`.
    nonisolated(unsafe) private static var responses: [String: Response] = [:]
    nonisolated(unsafe) private static var recordedRequests: [String: [URLRequest]] = [:]
    nonisolated(unsafe) private static var completedRequests: [String: Int] = [:]

    private let loadingLock = NSLock()
    // Guarded by `loadingLock`.
    private var stopped = false

    static func register(
        _ data: Data,
        path: String,
        statusCode: Int = 200,
        stallAfter: Int? = nil,
        failAfter: Int? = nil,
        declaresLength: Bool = false,
        acceptsRanges: Bool = false,
        dataAtStartTicks: [Int64: Data] = [:],
        statesStart: Bool = false
    ) -> URL {
        lock.withLock {
            responses[path] = Response(
                data: data, statusCode: statusCode, stallAfter: stallAfter, failAfter: failAfter,
                declaresLength: declaresLength, acceptsRanges: acceptsRanges, dataAtStartTicks: dataAtStartTicks,
                statesStart: statesStart
            )
            recordedRequests[path] = []
            completedRequests[path] = 0
        }
        return URL(string: "https://chunked.test\(path)")!
    }

    static func cache(_ data: Data, path: String, stallAfter: Int? = nil) {
        lock.withLock {
            responses[path] = Response(
                data: data, statusCode: 200, stallAfter: stallAfter, failAfter: nil,
                declaresLength: true, acceptsRanges: true, dataAtStartTicks: [:], statesStart: false
            )
        }
    }

    static func finishedRequests(_ path: String) -> Int {
        lock.withLock { completedRequests[path] ?? 0 }
    }

    static func requests(_ path: String) -> [URLRequest] {
        lock.withLock { recordedRequests[path] ?? [] }
    }

    static func requestedURLs(_ path: String) -> [URL] {
        requests(path).compactMap(\.url)
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "chunked.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let path = url.path(percentEncoded: false)
        var body = Self.lock.withLock {
            Self.recordedRequests[path, default: []].append(request)
            return Self.responses[path]
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let ticks =
            query.first { $0.name == "startTimeTicks" }?.value.flatMap(Int64.init)
            ?? query.first { $0.name == "timeOffset" }?.value.flatMap(Int64.init).map { $0 * 10_000_000 } ?? 0
        if let data = body?.dataAtStartTicks[ticks] { body?.data = data }
        var start = 0
        if body?.statusCode == 200, body?.declaresLength == true, body?.acceptsRanges == true,
            let range = request.value(forHTTPHeaderField: "Range"),
            let value = range.split(separator: "=").last?.split(separator: "-").first,
            let offset = Int(value), offset >= 0, offset < (body?.data.count ?? 0)
        {
            start = offset
            body?.statusCode = 206
        }
        guard !loadingLock.withLock({ stopped }) else { return }
        var headerFields = ["Content-Type": "audio/mpeg"]
        if body?.declaresLength == true {
            headerFields["Content-Length"] = String((body?.data.count ?? 0) - start)
        } else {
            headerFields["Transfer-Encoding"] = "chunked"
        }
        if body?.acceptsRanges == true { headerFields["Accept-Ranges"] = "bytes" }
        if body?.statesStart == true, ticks > 0 {
            headerFields["X-Allstarr-Start-Seconds"] = String(Double(ticks) / 10_000_000)
        }
        if body?.statusCode == 206 {
            let total = body?.data.count ?? 0
            headerFields["Content-Range"] = "bytes \(start)-\(total - 1)/\(total)"
        }
        let response = HTTPURLResponse(
            url: url, statusCode: body?.statusCode ?? 404, httpVersion: "HTTP/1.1",
            headerFields: headerFields
        )!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard let body else {
            Self.lock.withLock { Self.completedRequests[path, default: 0] += 1 }
            client.urlProtocolDidFinishLoading(self)
            return
        }
        let end = min(
            body.data.count, start == 0 ? body.stallAfter ?? body.data.count : body.data.count,
            body.failAfter ?? body.data.count)
        var offset = start
        while offset < end {
            guard !loadingLock.withLock({ stopped }) else { return }
            let count = min(8 * 1024, end - offset)
            client.urlProtocol(self, didLoad: body.data.subdata(in: offset..<(offset + count)))
            offset += count
        }
        guard !loadingLock.withLock({ stopped }) else { return }
        if body.failAfter != nil {
            client.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else if body.stallAfter == nil || end == body.data.count {
            Self.lock.withLock { Self.completedRequests[path, default: 0] += 1 }
            client.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        loadingLock.withLock { stopped = true }
    }
}
