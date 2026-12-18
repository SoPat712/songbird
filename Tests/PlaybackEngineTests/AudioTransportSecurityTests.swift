import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct AudioTransportSecurityTests {
    @Test(arguments: [false, true])
    func sparseCacheRefusesADowngradeUnlessTheTargetHostHasConsent(approved: Bool) async throws {
        let fixture = AudioSecurityFixture(redirect: true, data: Data([1, 2, 3, 4]))
        defer { fixture.close() }
        let directory = FileManager.default.temporaryDirectory.appending(path: "audio security \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try StreamCache(
            url: fixture.address, directory: directory, configuration: AudioSecurityProtocol.configuration,
            validateURL: validator(approvedHost: approved ? "audio.example.com" : nil)
        )
        defer { cache.cancel() }
        let deadline = Task {
            try await Task.sleep(for: .seconds(5))
            cache.cancel()
        }
        defer { deadline.cancel() }
        do {
            let length = try await Task.detached { try cache.length() }.value
            #expect(approved)
            #expect(length == 4)
        } catch {
            #expect(!approved)
            guard let failure = error as? StreamCache.Failure, case .network = failure else {
                Issue.record("Expected redirect policy failure, got \(error)")
                return
            }
        }
        #expect(fixture.targetRequests == (approved ? 1 : 0))
    }

    @Test(arguments: [false, true])
    func progressiveDecoderRefusesADowngradeUnlessTheTargetHostHasConsent(approved: Bool) async throws {
        let fixture = AudioSecurityFixture(redirect: true, data: try ProgressiveDecoderTests.fixture())
        defer { fixture.close() }
        let validate = validator(approvedHost: approved ? "audio.example.com" : nil)
        do {
            let decoder = try await Task.detached {
                try ProgressiveDecoder(
                    url: fixture.address, headers: [:], container: "mp3", startTime: 0,
                    configuration: AudioSecurityProtocol.configuration, timeout: 5, validateURL: validate
                )
            }.value
            #expect(approved)
            #expect(decoder.processingFormat.sampleRate == 44_100)
        } catch {
            #expect(!approved)
            guard let failure = error as? ProgressiveDecoder.Failure, case .network = failure else {
                Issue.record("Expected redirect policy failure, got \(error)")
                return
            }
        }
        #expect(fixture.targetRequests == (approved ? 1 : 0))
    }

    @Test(arguments: ["https://remote.example.com/audio", "http://nas.local/audio", "http://192.168.1.2/audio"])
    func defaultAudioPolicyAllowsHTTPSAndLocalHTTP(address: String) throws {
        try StreamCache.validateTransportURL(#require(URL(string: address)))
    }

    @Test func defaultAudioPolicyRefusesRemoteHTTPBeforeCreatingACache() throws {
        let url = try #require(URL(string: "http://remote.example.com/audio"))
        #expect(throws: URLError.self) { try StreamCache(url: url) }
        #expect(throws: URLError.self) {
            try ProgressiveDecoder(url: url, headers: [:], container: "mp3", startTime: 0)
        }
    }

    @Test func decoderThreadPermissionsAreCapturedAndRestored() throws {
        let url = try #require(URL(string: "http://audio.example.com/audio"))
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "captured audio security \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try StreamCache.withTransportValidation(validator(approvedHost: "audio.example.com")) {
            try StreamCache(url: url, directory: directory)
        }
        defer { cache.cancel() }
        #expect(throws: URLError.self) { try StreamCache(url: url, directory: directory) }
        #expect(throws: URLError.self) {
            try StreamCache.withTransportValidation(validator(approvedHost: "other.example.com")) {
                try StreamCache(url: url, directory: directory)
            }
        }
    }

    private func validator(approvedHost: String?) -> @Sendable (URL) throws -> Void {
        { url in
            if url.scheme == "http", let approvedHost, url.host(percentEncoded: false) == approvedHost { return }
            try StreamCache.validateTransportURL(url)
        }
    }
}

private struct AudioSecurityFixture: Sendable {
    let address: URL
    private let id = UUID().uuidString

    init(redirect: Bool, data: Data) {
        address = URL(string: "https://audio.example.com/\(id)/source")!
        AudioSecurityProtocol.entries.withLock { $0[id] = .init(redirect: redirect, data: data) }
    }

    var targetRequests: Int { AudioSecurityProtocol.entries.withLock { $0[id]?.targetRequests ?? 0 } }
    func close() { _ = AudioSecurityProtocol.entries.withLock { $0.removeValue(forKey: id) } }
}

// The entries Mutex guards response data and request counts; URLSession owns request/client.
private final class AudioSecurityProtocol: URLProtocol, @unchecked Sendable {
    struct Entry: Sendable {
        let redirect: Bool
        let data: Data
        var targetRequests = 0
    }
    static let entries = Mutex<[String: Entry]>([:])
    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AudioSecurityProtocol.self]
        return configuration
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
            let id = url.path(percentEncoded: false).split(separator: "/").first.map(String.init),
            let entry = Self.entries.withLock({ values -> Entry? in
                if url.lastPathComponent == "target" { values[id]?.targetRequests += 1 }
                return values[id]
            }), let client
        else { return }
        if entry.redirect, url.lastPathComponent == "source" {
            let target = URL(string: "http://audio.example.com/\(id)/target")!
            let response = HTTPURLResponse(
                url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            client.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Length": String(entry.data.count), "Content-Type": "audio/mpeg"])!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: entry.data)
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
