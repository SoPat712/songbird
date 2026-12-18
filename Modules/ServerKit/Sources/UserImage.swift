import Foundation
import JellyfinAPI
import OpenAPIRuntime
import OpenAPIURLSession

/// Jellyfin profile image URLs and the tags used to cache them.
public struct UserImage: Sendable {
    private let connection: JellyfinConnection

    /// Creates image access for a signed-in account.
    public init(connection: JellyfinConnection) {
        self.connection = connection
    }

    /// Creates image access for the server's public sign-in picker.
    public init(serverURL: URL, identity: ClientIdentity) {
        connection = JellyfinConnection(
            baseURL: serverURL, authorization: identity.authorizationHeader(token: nil),
            deviceId: identity.deviceId, userId: "", isAllstarr: false
        )
    }

    /// Builds a square profile image URL; a missing tag means the user has no image.
    public func url(userId: String, tag: String?, size: Int = 128) -> URL? {
        guard !userId.isEmpty, let tag, !tag.isEmpty, size > 0 else { return nil }
        return try? connection.url(
            path: ["Users", userId, "Images", "Primary"],
            query: [
                URLQueryItem(name: "fillWidth", value: String(size)),
                URLQueryItem(name: "fillHeight", value: String(size)),
                URLQueryItem(name: "quality", value: "90"),
                URLQueryItem(name: "tag", value: tag),
            ])
    }

    /// Reads the signed-in user's image tag from `/Users/Me`.
    public func currentTag(transport: any ClientTransport = URLSessionTransport.api) async throws -> String? {
        let response = try await connection.makeClient(transport: transport).getCurrentUser()
        let user = try response.ok.body.json
        return user.primaryImageTag.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Reads image tags for users shown in the public sign-in picker.
    public func publicTags(transport: any ClientTransport = URLSessionTransport.api) async throws -> [String: String] {
        let response = try await connection.makeClient(transport: transport).getPublicUsers()
        let users = try response.ok.body.json
        var tags: [String: String] = [:]
        for user in users {
            if let id = user.id, let tag = user.primaryImageTag, !tag.isEmpty {
                tags[id] = tag
            }
        }
        return tags
    }
}
