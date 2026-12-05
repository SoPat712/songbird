import Foundation
import Synchronization

// `registry` guards the registered responses; `loadingLock` serializes each request's callbacks.
final class ControlledStreamServer: URLProtocol, @unchecked Sendable {
    private struct Response: Sendable {
        let data: Data
        let initialBytes: Int
        let declaresLength: Bool
        var requests: [URLRequest] = []
        var active: [ControlledStreamServer] = []
        var cancellations = 0
    }

    private static let registry = Mutex<[String: Response]>([:])
    private let loadingLock = NSRecursiveLock()
    private var data = Data()
    private var offset = 0
    private var stopped = false
    private var finished = false

    static func register(_ data: Data, path: String, initialBytes: Int, declaresLength: Bool = false) -> URL {
        registry.withLock {
            $0[path] = Response(data: data, initialBytes: initialBytes, declaresLength: declaresLength)
        }
        return URL(string: "https://controlled-stream.test\(path)")!
    }

    static func requests(_ path: String) -> [URLRequest] {
        registry.withLock { $0[path]?.requests ?? [] }
    }

    static func cancellations(_ path: String) -> Int {
        registry.withLock { $0[path]?.cancellations ?? 0 }
    }

    static func finish(_ path: String) {
        let active = registry.withLock { $0[path]?.active ?? [] }
        for request in active { request.finishLoading() }
    }

    static func send(_ path: String, through byteCount: Int) {
        let active = registry.withLock { $0[path]?.active ?? [] }
        for request in active { request.sendMore(through: byteCount) }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ControlledStreamServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "controlled-stream.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped, let url = request.url, let client else { return }
        let response = Self.registry.withLock { registry -> Response? in
            guard var response = registry[url.path()] else { return nil }
            response.requests.append(request)
            response.active.append(self)
            registry[url.path()] = response
            return response
        }
        guard let response else {
            client.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        data = response.data
        var headers = ["Content-Type": "audio/mpeg"]
        if response.declaresLength { headers["Content-Length"] = String(data.count) }
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        send(through: min(data.count, response.initialBytes))
    }

    override func stopLoading() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped, !finished else { return }
        stopped = true
        removeActive(cancelled: true)
    }

    private func finishLoading() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        send(through: data.count)
    }

    private func sendMore(through byteCount: Int) {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        send(through: min(data.count, max(0, byteCount)))
    }

    // Called with `loadingLock` held, including recursive cancellation from a client callback.
    private func send(through end: Int) {
        guard let client else { return }
        while !stopped, !finished, offset < end {
            let next = min(end, offset + 8 * 1024)
            let chunk = data.subdata(in: offset..<next)
            offset = next
            client.urlProtocol(self, didLoad: chunk)
        }
        if !stopped, !finished, offset == data.count {
            finished = true
            client.urlProtocolDidFinishLoading(self)
            removeActive(cancelled: false)
        }
    }

    private func removeActive(cancelled: Bool) {
        guard let path = request.url?.path() else { return }
        Self.registry.withLock {
            $0[path]?.active.removeAll { $0 === self }
            if cancelled { $0[path]?.cancellations += 1 }
        }
    }
}
