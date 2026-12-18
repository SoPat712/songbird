import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct StreamCacheTests {
    @Test func anInitialFullResponseStillAllowsANonzeroRangeSeek() async throws {
        let body = Data((0..<(512 * 1024)).map { UInt8(truncatingIfNeeded: ($0 * 31) ^ ($0 >> 8)) })
        let path = "/initial-full-\(UUID().uuidString)"
        let url = InitialFullResponseServer.register(body, path: path)
        let cache = try StreamCache(
            url: url, configuration: InitialFullResponseServer.configuration, jumpDistance: 4096)
        defer { cache.cancel() }
        cache.start()
        try #require(await waitFor { cache.downloadedCount == 1024 })

        let finished = Mutex(false)
        let offset = 384 * 1024
        let read = Task.detached {
            defer { finished.withLock { $0 = true } }
            var bytes = [UInt8](repeating: 0, count: 1024)
            let count = try bytes.withUnsafeMutableBytes {
                try cache.read(into: $0.baseAddress!, offset: Int64(offset), count: $0.count)
            }
            return Data(bytes.prefix(count))
        }
        let completed = await waitFor { finished.withLock { $0 } }
        if !completed { cache.cancel() }
        try #require(completed)
        #expect(try await read.value == body.subdata(in: offset..<(offset + 1024)))
        // The bytes the seek skipped fill in afterwards.
        try #require(await waitFor { cache.isCached(0..<Int64(body.count)) })
        #expect(InitialFullResponseServer.requestedOffsets(path) == [0, offset, 1024])
        #expect(cache.requestsMade == 3)
    }

    private func waitFor(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        return predicate()
    }
}

// `registry` guards the response bytes and request offsets; instances hold no mutable state.
private final class InitialFullResponseServer: URLProtocol, @unchecked Sendable {
    private struct File: Sendable {
        let data: Data
        var offsets: [Int] = []
    }

    private static let registry = Mutex<[String: File]>([:])

    static func register(_ data: Data, path: String) -> URL {
        registry.withLock { $0[path] = File(data: data) }
        return URL(string: "https://initial-full.test\(path)")!
    }

    static func requestedOffsets(_ path: String) -> [Int] {
        registry.withLock { $0[path]?.offsets ?? [] }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InitialFullResponseServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "initial-full.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let start =
            request.value(forHTTPHeaderField: "Range")?
            .split(separator: "=").last?.split(separator: "-").first.flatMap { Int($0) } ?? 0
        let file = Self.registry.withLock { registry -> File? in
            registry[url.path()]?.offsets.append(start)
            return registry[url.path()]
        }
        guard let file else {
            client.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        var headers = ["Content-Length": String(file.data.count - start)]
        if start > 0 { headers["Content-Range"] = "bytes \(start)-\(file.data.count - 1)/\(file.data.count)" }
        let response = HTTPURLResponse(
            url: url, statusCode: start == 0 ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: headers
        )!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let end = start == 0 ? min(1024, file.data.count) : file.data.count
        client.urlProtocol(self, didLoad: file.data.subdata(in: start..<end))
        if start > 0 { client.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {}
}
