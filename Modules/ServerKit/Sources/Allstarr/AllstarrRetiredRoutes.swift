import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels

/// Where a call the generated client writes in allstarr's retired first API goes in its current one, for the calls
/// the two answer in the same shape (compared in allstarr's two specifications): only the route differs,
/// so the request is sent to the current route and everything that reads the answer stays as it is. Both live under
/// `/allstarr/v1`, the retired one's shapes are simply gone; a call moves only where the server's session announces
/// its feature, and a call that doesn't move is never sent.
enum AllstarrRetiredRoutes {
    struct Route: Equatable {
        var method: HTTPRequest.Method
        var path: String
    }

    /// The current route for a retired call, or nil when it has none on this server. `path` is the request's path
    /// with its query, as the client wrote it.
    static func moved(
        method: HTTPRequest.Method, path: String, supports: (AllstarrCapabilities.Feature) -> Bool
    ) -> Route? {
        guard let marker = path.range(of: "/allstarr/v1/") else { return nil }
        let mount = path[..<marker.lowerBound]
        let rest = path[marker.upperBound...]
        let query = rest.firstIndex(of: "?").map { String(rest[$0...]) } ?? ""
        let parts = rest.prefix { $0 != "?" }.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        func current(_ parts: [String], _ newMethod: HTTPRequest.Method? = nil) -> Route {
            Route(method: newMethod ?? method, path: mount + "/allstarr/v1/" + parts.joined(separator: "/") + query)
        }
        // A song's lyrics, also one version of them (`?sourceId=`): the same body on both versions.
        if parts.count == 3, parts[0] == "items", parts[2] == "lyrics", method == .get {
            return supports(.trackLyrics) ? current(["tracks", parts[1], "lyrics"]) : nil
        }
        if parts.count >= 4, parts[0] == "items", parts[2] == "lyrics" {
            guard supports(.lyricsSources) else { return nil }
            let track = ["tracks", parts[1], "lyrics"]
            if parts.count == 4, parts[3] == "sources", method == .get { return current(track + ["sources"]) }
            if parts.count == 4, parts[3] == "source", method == .put { return current(track + ["source"]) }
            // The retired API cleared a choice with a POST; the current one deletes it, with the same body.
            if parts.count == 5, parts[3] == "source", parts[4] == "clear", method == .post {
                return current(track + ["source"], .delete)
            }
            return nil
        }
        if parts.count >= 3, parts[0] == "items", parts[2] == "match" {
            guard supports(.trackMatch) else { return nil }
            let track = ["tracks", parts[1], "match"]
            if parts.count == 3, [.get, .put, .delete].contains(method) { return current(track) }
            if parts.count == 4, parts[3] == "reject", method == .post { return current(track + ["reject"]) }
            return nil
        }
        if parts == ["reports"], method == .post, supports(.reports) { return current(parts) }
        if parts.count == 3, parts[0] == "providers", parts[2] == "icon", method == .get, supports(.providerIcons) {
            return current(parts)
        }
        return nil
    }
}

/// Sends the generated client's retired calls to their current routes (`AllstarrRetiredRoutes`). Callers check the
/// feature before calling; a call with no current route here fails as a route the server doesn't have, unsent.
struct AllstarrRetiredRouteMiddleware: ClientMiddleware {
    let capabilities: AllstarrCapabilities?

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard let path = request.path, path.contains("/allstarr/v1/") else {
            return try await next(request, body, baseURL)
        }
        guard let capabilities,
            let moved = AllstarrRetiredRoutes.moved(method: request.method, path: path, supports: capabilities.supports)
        else { throw AllstarrServiceError.notFound }
        var request = request
        request.method = moved.method
        request.path = moved.path
        return try await next(request, body, baseURL)
    }
}
