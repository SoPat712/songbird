import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels

/// Where a call the generated client writes in allstarr's retired first API goes in its current one, for the calls
/// the two answer in the same shape (compared in allstarr's two specifications, 2026-11-19): only the route differs,
/// so the request is sent to the current route and everything that reads the answer stays as it is. Both live under
/// `/allstarr/v1`, the retired one's shapes are simply gone; a call moves only where the server's session announces
/// its feature, and a call that doesn't move is never sent.
enum AllstarrV2Routes {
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
        func v2(_ parts: [String], _ newMethod: HTTPRequest.Method? = nil) -> Route {
            Route(method: newMethod ?? method, path: mount + "/allstarr/v1/" + parts.joined(separator: "/") + query)
        }
        // A song's lyrics, also one version of them (`?sourceId=`): the same body on both versions.
        if parts.count == 3, parts[0] == "items", parts[2] == "lyrics", method == .get {
            return supports(.v2TrackLyrics) ? v2(["tracks", parts[1], "lyrics"]) : nil
        }
        if parts.count >= 4, parts[0] == "items", parts[2] == "lyrics" {
            guard supports(.v2LyricsSources) else { return nil }
            let track = ["tracks", parts[1], "lyrics"]
            if parts.count == 4, parts[3] == "sources", method == .get { return v2(track + ["sources"]) }
            if parts.count == 4, parts[3] == "source", method == .put { return v2(track + ["source"]) }
            // v1 cleared a choice with a POST; v2 deletes it, with the same body.
            if parts.count == 5, parts[3] == "source", parts[4] == "clear", method == .post {
                return v2(track + ["source"], .delete)
            }
            return nil
        }
        if parts.count >= 3, parts[0] == "items", parts[2] == "match" {
            guard supports(.v2TrackMatch) else { return nil }
            let track = ["tracks", parts[1], "match"]
            if parts.count == 3, [.get, .put, .delete].contains(method) { return v2(track) }
            if parts.count == 4, parts[3] == "reject", method == .post { return v2(track + ["reject"]) }
            return nil
        }
        if parts == ["reports"], method == .post, supports(.v2Reports) { return v2(parts) }
        if parts.count == 3, parts[0] == "providers", parts[2] == "icon", method == .get, supports(.v2ProviderIcons) {
            return v2(parts)
        }
        return nil
    }
}

/// Sends the generated client's retired calls to their current routes (`AllstarrV2Routes`). Callers check the
/// feature before calling; a call with no current route here fails as a route the server doesn't have, unsent.
struct AllstarrV2RouteMiddleware: ClientMiddleware {
    let capabilities: AllstarrCapabilities?

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard let path = request.path, path.contains("/allstarr/v1/") else { return try await next(request, body, baseURL) }
        guard let capabilities,
              let moved = AllstarrV2Routes.moved(method: request.method, path: path, supports: capabilities.supports)
        else { throw AllstarrServiceError.notFound }
        var request = request
        request.method = moved.method
        request.path = moved.path
        return try await next(request, body, baseURL)
    }
}
