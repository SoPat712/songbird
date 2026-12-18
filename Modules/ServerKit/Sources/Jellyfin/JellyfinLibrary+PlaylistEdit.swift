import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime

extension JellyfinLibrary {
    /// Renames a playlist without replacing its songs or sharing permissions.
    public func renamePlaylist(id: String, name: String) async throws {
        struct Rename: Encodable { let Name: String }
        let body = try JSONEncoder().encode(Rename(Name: name))
        try await editPlaylist(path: ["Playlists", id], method: .post, body: body, operation: "UpdatePlaylist")
    }

    /// Deletes the playlist through Jellyfin's item deletion endpoint.
    public func deletePlaylist(id: String) async throws {
        try await editPlaylist(path: ["Items", id], method: .delete, body: nil, operation: "DeleteItem")
    }

    /// Moves a playlist entry, rather than every copy of a song, to a zero-based index.
    public func move(entryId: String, inPlaylist playlistId: String, to index: Int) async throws {
        guard index >= 0, let newIndex = Int32(exactly: index) else {
            throw PlaylistEditError.invalidIndex
        }
        invalidateReads()
        defer { invalidateReads() }
        let response = try await client.moveItem(
            .init(
                path: .init(
                    playlistId: playlistId, itemId: entryId, newIndex: newIndex
                )))
        _ = try response.noContent
    }

    /// The playlist's last media addition date, falling back to its creation date.
    public func playlistUpdatedDate(id: String) async throws -> Date? {
        let response = try await client.getItem(
            .init(
                path: .init(itemId: id), query: .init(userId: connection.userId)
            ))
        let item = try response.ok.body.json
        return item.dateLastMediaAdded ?? item.dateCreated
    }
}

extension JellyfinLibrary {
    // These two operations are absent from the bundled generated client.
    fileprivate func editPlaylist(
        path: [String], method: HTTPRequest.Method, body: Data?, operation: String
    ) async throws {
        let url = try connection.url(path: path, query: [])
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        let requestPath = components.percentEncodedPath
        let authority = (components.percentEncodedHost ?? "") + (components.port.map { ":\($0)" } ?? "")
        components.percentEncodedPath = ""
        components.query = nil
        guard let origin = components.url else { throw URLError(.badURL) }
        var request = HTTPRequest(method: method, scheme: url.scheme, authority: authority, path: requestPath)
        for (name, value) in connection.headers {
            if let field = HTTPField.Name(name) { request.headerFields[field] = value }
        }
        request.headerFields[.accept] = "application/json"
        if body != nil { request.headerFields[.contentType] = "application/json" }
        invalidateReads()
        defer { invalidateReads() }
        let (response, responseBody) = try await playlistTransport.send(
            request, body: body.map { HTTPBody($0) }, baseURL: origin, operationID: operation
        )
        if let responseBody { _ = try await Data(collecting: responseBody, upTo: 1_000_000) }
        try Task.checkCancellation()
        guard response.status == .noContent else { throw PlaylistEditError.httpStatus(response.status.code) }
    }
}

private enum PlaylistEditError: Error {
    case invalidIndex
    case httpStatus(Int)
}
