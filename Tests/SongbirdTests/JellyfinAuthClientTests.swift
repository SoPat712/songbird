import Foundation
import ServerKit
import Testing

struct JellyfinAuthClientTests {
    @Test(arguments: [500, 503]) func serverFailuresDuringSignInHavePublicError(status: Int) async throws {
        let server = ServerTestSession { request in
            #expect(request.url?.path == "/Users/AuthenticateByName")
            #expect(request.httpMethod == "POST")
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (response, Data())
        }
        defer { withExtendedLifetime(server) {} }
        let client = JellyfinAuthClient(
            identity: ClientIdentity(version: "1", deviceName: "Tests", deviceId: "test-device"),
            session: server.session
        )

        await #expect(throws: ServerError.serverProblem) {
            try await client.signIn(at: server.address, username: "listener", password: "password")
        }
        #expect(
            ServerError.serverProblem.localizedDescription == "The server is having trouble. Try again in a moment.")
    }

    @Test(arguments: [400, 401]) func invalidCredentialsKeepTheirError(status: Int) async throws {
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (response, Data())
        }
        defer { withExtendedLifetime(server) {} }
        let client = JellyfinAuthClient(
            identity: ClientIdentity(version: "1", deviceName: "Tests", deviceId: "test-device"),
            session: server.session
        )

        await #expect(throws: ServerError.wrongCredentials) {
            try await client.signIn(at: server.address, username: "listener", password: "password")
        }
    }
}
