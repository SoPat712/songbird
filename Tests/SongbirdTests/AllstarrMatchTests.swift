import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct AllstarrMatchTests {
    @Test func missingSnapshotReturnsNil() async throws {
        let service = matchTestService(
            status: .notFound, responseBody: #"{"code":"not_found","error":"No snapshot in this listener's view."}"#)

        #expect(try await service.match(itemId: "library-song") == nil)
    }

    @Test func unavailableMatchRemainsAnError() async throws {
        let service = matchTestService(
            status: .serviceUnavailable, responseBody: #"{"code":"unavailable","error":"Try later."}"#)

        await #expect(throws: AllstarrServiceError.unavailable) {
            try await service.match(itemId: "library-song")
        }
    }
}

private func matchTestService(status: HTTPResponse.Status, responseBody: String) -> AllstarrService {
    AllstarrService(
        connection: JellyfinConnection(
            baseURL: URL(string: "https://music.example")!,
            authorization: "test-token", deviceId: "device", userId: "listener", isAllstarr: true
        ),
        capabilities: .init(serverVersion: "2", apiVersion: 2, features: ["trackMatch": true]),
        transport: MatchTestTransport(status: status, responseBody: responseBody)
    )
}

private struct MatchTestTransport: ClientTransport {
    let status: HTTPResponse.Status
    let responseBody: String

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(operationID == "getItemMatch")
        #expect(request.method == .get)
        #expect(request.path == "/allstarr/v1/tracks/library-song/match")
        var response = HTTPResponse(status: status)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(responseBody))
    }
}
