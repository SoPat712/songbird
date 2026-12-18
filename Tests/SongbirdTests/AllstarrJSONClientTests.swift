import Foundation
import ServerKit
import SongbirdModels
import Testing

/// The small client for allstarr routes the generated client doesn't describe yet, and what's built on it:
/// the dashboard link and the heart setting.
struct AllstarrJSONClientTests {
    @Test func readsJSONWithTheConnectionsAuthorization() async throws {
        let server = ServerTestSession { request in
            #expect(request.url?.path == "/allstarr/v1/me/preferences")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "test-authorization")
            return try jsonResponse(request, body: #"{"heartAction":"addToLibrary"}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let client = AllstarrJSONClient(connection: connection(server), session: server.session)

        let preferences: AllstarrPreferences = try await client.get("allstarr/v1/me/preferences")

        #expect(preferences.heartAction == .addToLibrary)
    }

    @Test func mapsErrorsLikeTheGeneratedClient() async {
        let server = ServerTestSession { request in
            try jsonResponse(request, status: request.url?.path.hasSuffix("missing") == true ? 404 : 503)
        }
        defer { withExtendedLifetime(server) {} }
        let client = AllstarrJSONClient(connection: connection(server), session: server.session)

        await #expect(throws: AllstarrServiceError.notFound) {
            let _: AllstarrPreferences = try await client.get("allstarr/v1/missing")
        }
        await #expect(throws: AllstarrServiceError.unavailable) {
            let _: AllstarrPreferences = try await client.get("allstarr/v1/busy")
        }
    }

    @Test func savingTheHeartActionSendsOnlyThatChoice() async throws {
        let server = ServerTestSession { request in
            #expect(request.httpMethod == "PATCH")
            #expect(request.url?.path == "/allstarr/v1/me/preferences")
            return try jsonResponse(request, body: #"{"heartAction":"heart"}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let capabilities = AllstarrCapabilities(serverVersion: "test", apiVersion: 2, features: ["preferences": true])
        let preferences = try #require(
            AllstarrPreferencesClient(
                connection: connection(server), capabilities: capabilities, session: server.session
            ))

        #expect(try await preferences.setHeartAction(.heart).heartAction == .heart)
    }

    /// A server that doesn't announce the preferences, or turns them off, has none to read.
    @Test(arguments: [[:], ["preferences": false]])
    func thePreferencesClientNeedsTheFeature(features: [String: Bool]) {
        let capabilities = AllstarrCapabilities(serverVersion: "test", apiVersion: 2, features: features)
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example")!, authorization: "a", deviceId: "d", userId: "u",
            isAllstarr: true
        )
        #expect(AllstarrPreferencesClient(connection: connection, capabilities: capabilities) == nil)
    }

    /// The dashboard opens at its own address, even on a server that offers a one-time link: nothing is asked of
    /// the server on the way.
    @Test func theDashboardOpensAtItsOwnAddress() async throws {
        let server = ServerTestSession { request in
            Issue.record("the dashboard asked the server for \(request.url?.path ?? "?")")
            return try jsonResponse(request, status: 500)
        }
        defer { withExtendedLifetime(server) {} }
        let capabilities = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 1, features: ["dashboardLink": true],
            dashboard: .init(url: "https://admin.example")
        )
        let dashboard = try #require(AllstarrDashboard(connection: connection(server), capabilities: capabilities))

        #expect(dashboard.url == URL(string: "https://admin.example"))
        #expect(AllstarrDashboard(connection: connection(server), capabilities: nil) == nil)
    }

    @Test(arguments: ["ftp://admin.example/dashboard", "file:///dashboard"])
    func theDashboardRejectsNonHTTPAddresses(address: String) {
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin/")!, authorization: "a",
            deviceId: "d", userId: "u", isAllstarr: true
        )
        let capabilities = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 1, features: [:], dashboard: .init(url: address)
        )

        #expect(AllstarrDashboard(connection: connection, capabilities: capabilities) == nil)
    }

    @Test func aRelativeDashboardAddressResolvesAgainstTheConnection() throws {
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin/")!, authorization: "a",
            deviceId: "d", userId: "u", isAllstarr: true
        )
        let capabilities = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 1, features: [:], dashboard: .init(url: "dashboard/")
        )
        let dashboard = try #require(AllstarrDashboard(connection: connection, capabilities: capabilities))

        #expect(dashboard.url == URL(string: "https://music.example/jellyfin/dashboard/"))
        #expect(dashboard.url?.baseURL == nil)
    }

    private func connection(_ server: ServerTestSession) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: server.address, authorization: "test-authorization", deviceId: "device", userId: "user",
            isAllstarr: true
        )
    }
}

private func jsonResponse(_ request: URLRequest, status: Int = 200, body: String = "") throws -> (HTTPURLResponse, Data)
{
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}
