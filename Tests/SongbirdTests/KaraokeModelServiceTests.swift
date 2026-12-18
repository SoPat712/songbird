import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct KaraokeModelServiceTests {
    @Test func decodesManifest() throws {
        let value = try JSONDecoder().decode(KaraokeModelManifest.self, from: Data(karaokeManifestJSON.utf8))
        #expect(value.version == "htdemucs-ane-1")
        #expect(value.sizeBytes == 79_965_006)
        #expect(value.computeUnits == "neuralEngine")
        #expect(value.license == "MIT")
        try value.validate()
    }

    @Test func capabilityGateMakesNoRequestsForPlainOrUnsupportedServers() async throws {
        let server = ServerTestSession { _ in
            Issue.record("An unsupported server must not receive a model request")
            throw URLError(.unsupportedURL)
        }
        let advertised = AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["karaokeModel": true])
        for isAllstarr in [false, true] {
            let connection = modelTestConnection(server.address, isAllstarr: isAllstarr)
            let service = AllstarrService(connection: connection, capabilities: isAllstarr ? nil : advertised)
            let manifest = try await service.karaokeModel(session: server.session)
            #expect(manifest == nil)
        }
        // Turned off, or not announced.
        for features in [["karaokeModel": false], [:]] {
            let disabled = AllstarrService(
                connection: modelTestConnection(server.address),
                capabilities: AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: features)
            )
            let manifest = try await disabled.karaokeModel(session: server.session)
            #expect(manifest == nil)
        }
        withExtendedLifetime(server) {}
    }

    @Test func authenticatedMetadataAndFileRequestsKeepTheServerBasePath() async throws {
        let server = ServerTestSession { request in
            #expect(request.url?.path(percentEncoded: false) == "/music/allstarr/v1/models/karaoke")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "model-test-token")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            let response = try #require(
                HTTPURLResponse(url: try modelRequestURL(request), statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (response, Data(karaokeManifestJSON.utf8))
        }
        let service = AllstarrService(
            connection: modelTestConnection(server.address.appending(path: "music")),
            capabilities: modelTestCapabilities
        )
        let fetched = try await service.karaokeModel(session: server.session)
        let manifest = try #require(fetched)
        let url = try service.karaokeModelURL(for: manifest)
        #expect(url.path(percentEncoded: false) == "/music/allstarr/v1/models/karaoke/htdemucs-ane-1/file")
        let request = try service.karaokeModelRequest(for: manifest, allowsCellular: false)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "model-test-token")
        #expect(!request.allowsCellularAccess)
        #expect(!request.allowsExpensiveNetworkAccess)
        #expect(!request.allowsConstrainedNetworkAccess)
        let cellular = try service.karaokeModelRequest(for: manifest, allowsCellular: true)
        #expect(cellular.allowsCellularAccess)
        #expect(cellular.allowsExpensiveNetworkAccess)
        #expect(!cellular.allowsConstrainedNetworkAccess)
        withExtendedLifetime(server) {}
    }

    @Test func disabledEndpointReturnsNil() async throws {
        let server = ServerTestSession { request in
            let response = try #require(
                HTTPURLResponse(url: try modelRequestURL(request), statusCode: 404, httpVersion: nil, headerFields: nil)
            )
            return (response, Data())
        }
        let service = AllstarrService(
            connection: modelTestConnection(server.address), capabilities: modelTestCapabilities)
        let manifest = try await service.karaokeModel(session: server.session)
        #expect(manifest == nil)
        withExtendedLifetime(server) {}
    }

    @Test func rejectsRemoteAndTraversalModelRoutes() throws {
        let service = AllstarrService(
            connection: modelTestConnection(URL(string: "https://music.test")!), capabilities: modelTestCapabilities)
        for url in [
            "https://other.test/model.aar", "//other.test/model.aar", "/allstarr/v1/models/karaoke/../file",
            "/allstarr/v1/models/karaoke/%2e%2e/file", "/allstarr/v3/models/karaoke/model/file",
        ] {
            let manifest = modelTestManifest(url: url)
            #expect(throws: (any Error).self) { try service.karaokeModelURL(for: manifest) }
        }
    }

    /// Servers named their routes "v2" for a while before calling them "v1"; a model file named under either is
    /// fetched from that server.
    @Test(arguments: ["v1", "v2"])
    func acceptsTheModelFileUnderEitherNameOfTheServersRoutes(version: String) throws {
        let service = AllstarrService(
            connection: modelTestConnection(URL(string: "https://music.test")!), capabilities: modelTestCapabilities)
        let manifest = modelTestManifest(url: "/allstarr/\(version)/models/karaoke/htdemucs-ane-1/file")
        #expect(
            try service.karaokeModelURL(for: manifest).path(percentEncoded: false)
                == "/allstarr/\(version)/models/karaoke/htdemucs-ane-1/file")
    }

    @Test func rejectsVersionsThatCouldReplaceStoreMetadata() {
        for version in ["..", "../v2", ".install-v2", "Transfer", "TRANSFER", "installed.json", "cellular.json"] {
            let manifest = modelTestManifest(version: version)
            #expect(throws: (any Error).self) { try manifest.validate() }
        }
    }
}

private let karaokeManifestJSON =
    #"{"version":"htdemucs-ane-1","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","sizeBytes":79965006,"computeUnits":"neuralEngine","url":"/allstarr/v1/models/karaoke/htdemucs-ane-1/file","license":"MIT"}"#

let modelTestCapabilities = AllstarrCapabilities(
    serverVersion: "2", apiVersion: 2, features: ["karaokeModel": true]
)

func modelTestConnection(_ url: URL, isAllstarr: Bool = true) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: url, authorization: "model-test-token", deviceId: "model-test-device", userId: "listener",
        isAllstarr: isAllstarr)
}

func modelTestManifest(version: String = "htdemucs-ane-1", url: String? = nil) -> KaraokeModelManifest {
    KaraokeModelManifest(
        version: version, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", sizeBytes: 3,
        computeUnits: "neuralEngine", url: url ?? "/allstarr/v1/models/karaoke/\(version)/file", license: "MIT"
    )
}

private func modelRequestURL(_ request: URLRequest) throws -> URL {
    guard let url = request.url else { throw URLError(.badURL) }
    return url
}
