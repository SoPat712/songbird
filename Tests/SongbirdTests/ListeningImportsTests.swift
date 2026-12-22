import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct ListeningImportsTests {
    @Test func importsDecodePublishedFieldsAndKeepIncompleteRecords() throws {
        let answer = try JSONDecoder().decode(
            AllstarrHistoryImportsAnswer.self,
            from: Data(
                #"""
                [
                  {"importId":"first","displayFileName":"Listening history.json","preview":{"format":"orbit-history"},
                   "sourceName":"Orbit",
                   "expiresAt":"2026-11-09T12:00:00.250Z","importedRows":7209,"resolvedRows":7000,
                   "state":2,"jobState":"completed"},
                  {"importId":"second","preview":{"format":"future-source"},"state":"future-state",
                   "importedRows":{},"expiresAt":"bad-date"},
                  {}, null, false
                ]
                """#.utf8))

        #expect(answer.imports.count == 3)
        let first = try #require(answer.imports.first)
        #expect(first.importId == "first" && first.displayFileName == "Listening history.json")
        #expect(
            first.format == "orbit-history" && first.sourceName == "Orbit" && first.state == "2"
                && first.jobState == "completed")
        #expect(first.importedRows == 7209 && first.resolvedRows == 7000)
        #expect(first.expiresAt == Date(timeIntervalSince1970: 1_794_225_600.25))
        #expect(answer.imports[1].sourceName == nil)
        #expect(answer.imports[1].format == "future-source" && answer.imports[1].state == "future-state")
        #expect(answer.imports[1].expiresAt == nil && answer.imports[1].importedRows == nil)
        #expect(answer.imports[2].importId == nil && answer.imports[2].resolvedRows == nil)
    }

    @Test func importsListUsesThePublishedArrayAndAuthorization() async throws {
        let server = ServerTestSession { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path(percentEncoded: false) == "/jellyfin/allstarr/v1/me/history/imports")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "test-authorization")
            return try importsResponse(request, body: #"[{"importId":"one","state":2},{}]"#)
        }
        defer { withExtendedLifetime(server) {} }
        let client = try #require(
            AllstarrHistoryImports(
                connection: importsConnection(server.address.appending(path: "jellyfin")),
                capabilities: importsCapabilities(), session: server.session
            ))

        let imports = try await client.imports()

        #expect(imports.count == 2 && imports.first?.state == "2")
    }

    /// The recheck is asked without its examples: the four counts are all the app reads.
    @Test func recheckAsksOnceForTheCountsAlone() async throws {
        let server = ServerTestSession { request in
            #expect(request.httpMethod == "GET")
            let url = try #require(request.url)
            #expect(url.path(percentEncoded: false) == "/allstarr/v1/me/history/imports/recheck")
            #expect(url.query == "examples=false")
            return try importsResponse(
                request, body: #"{"songs":40,"unchecked":3,"doubtful":2,"doubtfulPlays":12,"examples":[]}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let client = try #require(
            AllstarrHistoryImports(
                connection: importsConnection(server.address), capabilities: importsCapabilities(),
                session: server.session
            ))

        let answer = try await client.recheck()
        let result = try #require(answer)

        #expect(result.songs == 40 && result.unchecked == 3)
        #expect(result.doubtful == 2 && result.doubtfulPlays == 12)
        let partial = try JSONDecoder().decode(
            AllstarrHistoryRecheck.self, from: Data(#"{"songs":4,"unchecked":{}}"#.utf8))
        #expect(partial.songs == 4 && partial.unchecked == nil && partial.doubtfulPlays == nil)
    }

    @Test func unadvertisedRecheckDoesNotSendARequest() async throws {
        let server = ServerTestSession { request in
            Issue.record("An unadvertised recheck must not send a request")
            return try importsResponse(request, body: "{}")
        }
        defer { withExtendedLifetime(server) {} }
        let client = try #require(
            AllstarrHistoryImports(
                connection: importsConnection(server.address), capabilities: importsCapabilities(recheck: false),
                session: server.session
            ))

        let result = try await client.recheck()

        #expect(!client.supportsRecheck && result == nil)
    }

    @Test(arguments: [nil, false, true] as [Bool?], [false, true])
    func importsRequireTheFeatureAndAllstarr(feature: Bool?, isAllstarr: Bool) {
        let capabilities = feature.map {
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["historyImports": $0])
        }
        let client = AllstarrHistoryImports(
            connection: importsConnection(URL(string: "https://music.example")!, isAllstarr: isAllstarr),
            capabilities: capabilities
        )
        #expect((client != nil) == (isAllstarr && feature == true))
    }

    @Test func listeningFeatureNamesMatchTheContract() {
        let features: [AllstarrCapabilities.Feature] = [.playActivity, .historyImports, .historyRecheck]
        #expect(features.map(\.rawValue) == ["playActivity", "historyImports", "historyRecheck"])
    }
}

private func importsConnection(_ baseURL: URL, isAllstarr: Bool = true) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: baseURL, authorization: "test-authorization", deviceId: "device", userId: "listener",
        isAllstarr: isAllstarr
    )
}

private func importsCapabilities(recheck: Bool = true) -> AllstarrCapabilities {
    AllstarrCapabilities(
        serverVersion: "2", apiVersion: 2, features: ["historyImports": true, "historyRecheck": recheck])
}

private func importsResponse(_ request: URLRequest, body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}
