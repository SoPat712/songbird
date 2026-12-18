import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import Testing

struct UserImageTests {
    private var connection: JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin/")!,
            authorization: "test-authorization", deviceId: "test-device",
            userId: "user-1", isAllstarr: false
        )
    }

    @Test func profileURLPreservesServerPathTagAndSquareSize() throws {
        let url = try #require(UserImage(connection: connection).url(userId: "user-1", tag: "profile-tag", size: 192))
        #expect(url.path(percentEncoded: false) == "/jellyfin/Users/user-1/Images/Primary")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query == ["fillWidth": "192", "fillHeight": "192", "quality": "90", "tag": "profile-tag"])
        #expect(url.user() == nil)
        #expect(!url.absoluteString.contains(connection.authorization))
    }

    @Test func defaultSizeIsSuitableForAccountButtons() throws {
        let url = try #require(UserImage(connection: connection).url(userId: "user-1", tag: "profile-tag"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "fillWidth", value: "128")))
        #expect(items.contains(URLQueryItem(name: "fillHeight", value: "128")))
    }

    @Test func profileURLEscapesUserAndTag() throws {
        let url = try #require(UserImage(connection: connection).url(userId: "user/name +", tag: "tag+/&=?"))
        #expect(url.absoluteString.contains("/Users/user%2Fname%20%2B/Images/Primary"))
        #expect(url.absoluteString.contains("tag=tag%2B%2F%26%3D%3F"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "tag" }?.value == "tag+/&=?")
    }

    @Test func missingOrEmptyTagUsesInitialFallback() {
        let images = UserImage(connection: connection)
        #expect(images.url(userId: "user-1", tag: nil) == nil)
        #expect(images.url(userId: "user-1", tag: "") == nil)
    }

    @Test(arguments: [0, -1]) func invalidSizeHasNoImageURL(size: Int) {
        #expect(UserImage(connection: connection).url(userId: "user-1", tag: "profile-tag", size: size) == nil)
    }

    @Test func missingUserHasNoImageURL() {
        #expect(UserImage(connection: connection).url(userId: "", tag: "profile-tag") == nil)
    }

    @Test func currentTagComesFromAuthenticatedUserRecord() async throws {
        let transport = UserImageTransport { request, operationID in
            #expect(operationID == "GetCurrentUser")
            #expect(request.path == "/Users/Me")
            #expect(request.headerFields[.authorization] == "test-authorization")
            return #"{"Id":"user-1","PrimaryImageTag":"current-profile"}"#
        }
        let tag = try await UserImage(connection: connection).currentTag(transport: transport)
        #expect(tag == "current-profile")
    }

    @Test(arguments: [#"{"Id":"user-1"}"#, #"{"Id":"user-1","PrimaryImageTag":""}"#])
    func currentUserWithoutImageUsesInitialFallback(json: String) async throws {
        let transport = UserImageTransport { _, _ in json }
        let images = UserImage(connection: connection)
        let tag = try await images.currentTag(transport: transport)
        #expect(tag == nil)
        #expect(images.url(userId: "user-1", tag: tag) == nil)
    }

    @Test func publicTagsBelongToTheirOwnUsers() async throws {
        let identity = ClientIdentity(version: "1", deviceName: "Tests", deviceId: "test-device")
        let images = UserImage(serverURL: connection.baseURL, identity: identity)
        let transport = UserImageTransport { request, operationID in
            #expect(operationID == "GetPublicUsers")
            #expect(request.path == "/Users/Public")
            #expect(request.headerFields[.authorization] == identity.authorizationHeader(token: nil))
            return
                #"[{"Id":"user-1","PrimaryImageTag":"first-profile"},{"Id":"user-2","PrimaryImageTag":"second-profile"},{"Id":"user-3"},{"Id":"user-4","PrimaryImageTag":""}]"#
        }
        let tags = try await images.publicTags(transport: transport)
        #expect(tags == ["user-1": "first-profile", "user-2": "second-profile"])
        let url = try #require(images.url(userId: "user-2", tag: tags["user-2"]))
        #expect(url.path(percentEncoded: false) == "/jellyfin/Users/user-2/Images/Primary")
        #expect(images.url(userId: "user-3", tag: tags["user-3"]) == nil)
    }
}

private struct UserImageTransport: ClientTransport {
    let reply: @Sendable (HTTPRequest, String) throws -> String

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let json = try reply(request, operationID)
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
